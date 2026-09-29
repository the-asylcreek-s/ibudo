import Foundation
import IbudoCore
import Testing

@Suite("SSHProfileContractSwiftPMTests")
struct SSHProfileContractSwiftPMTests {
  @Test
  func credentialSharingAllowsOnlyLoginAndAdministrator() throws {
    let sharedID = SSHCredentialID(UUID())
    let distinctID = SSHCredentialID(UUID())
    let allowed = try SSHProfile(
      id: UUID(), displayName: "Profile", address: "host.example", credentialLinks: [
      SSHProfileCredentialLink(purpose: .loginPassword, credentialID: sharedID),
      SSHProfileCredentialLink(purpose: .administratorPassword, credentialID: sharedID),
      SSHProfileCredentialLink(purpose: .privateKeyPassphrase, credentialID: distinctID),
      ], createdAt: timestamp, updatedAt: timestamp)
    #expect(allowed.credentialLinks.count == 3)

    for purposes in [
      [SSHCredentialPurpose.loginPassword, .privateKeyPassphrase],
      [.privateKeyPassphrase, .administratorPassword],
      [.loginPassword, .privateKeyPassphrase, .administratorPassword],
    ] {
      #expect(throws: SSHProfileValidationError.invalidCredentialLink) {
        _ = try SSHProfile(
          id: UUID(), displayName: "Profile", address: "host.example",
          credentialLinks: purposes.map {
            SSHProfileCredentialLink(purpose: $0, credentialID: sharedID)
          }, createdAt: timestamp, updatedAt: timestamp)
      }
    }

    let encoded = try JSONEncoder().encode(allowed)
    #expect(try JSONDecoder().decode(SSHProfile.self, from: encoded) == allowed)
    let object = try #require(
      try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    var malformed = object
    var links = try #require(malformed["credentialLinks"] as? [[String: Any]])
    links[2]["credentialID"] = links[0]["credentialID"]
    malformed["credentialLinks"] = links
    #expect(throws: SSHProfileValidationError.invalidCredentialLink) {
      try JSONDecoder().decode(
        SSHProfile.self,
        from: JSONSerialization.data(withJSONObject: malformed))
    }
  }
  @Test
  func profileRejectsRevisionOutsideSQLiteRangeAndNonFiniteTimestamps() throws {
    let timestamp = Date(timeIntervalSince1970: 1)

    #expect(throws: SSHProfileValidationError.invalidRevision) {
      _ = try SSHProfile(
        profileRevision: UInt64.max, displayName: "host", address: "host",
        createdAt: timestamp, updatedAt: timestamp)
    }
    let valid = try SSHProfile(
      displayName: "host", address: "host", createdAt: timestamp, updatedAt: timestamp)
    let encoded = String(decoding: try JSONEncoder().encode(valid), as: UTF8.self)
    let oversizedRevision = encoded.replacingOccurrences(
      of: "\"profileRevision\":1", with: "\"profileRevision\":18446744073709551615")
    #expect(throws: SSHProfileValidationError.invalidRevision) {
      _ = try JSONDecoder().decode(SSHProfile.self, from: Data(oversizedRevision.utf8))
    }
    for interval in [Double.nan, Double.infinity, -Double.infinity] {
      #expect(throws: SSHProfileValidationError.invalidTimestampOrder) {
        _ = try SSHProfile(
          displayName: "host", address: "host",
          createdAt: Date(timeIntervalSince1970: interval), updatedAt: timestamp)
      }
    }
  }

  private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

  @Test
  func profileDefaultsAndTypedValuesRoundTrip() throws {
    let profile = try SSHProfile(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: "~/.ssh/prod")],
      supportedOptions: try SSHProfileOptions(
        identitiesOnly: .yes,
        addKeysToAgent: .confirm,
        setEnv: [try SSHEnvironmentAssignment(name: "REGION", value: "west")],
        permitLocalCommand: .yes,
        localCommand: "notify-send connected"
      ),
      credentialLinks: [
        SSHProfileCredentialLink(purpose: .loginPassword, credentialID: SSHCredentialID(UUID()))
      ],
      tags: ["production"],
      isFavorite: true,
      createdAt: timestamp,
      updatedAt: timestamp
    )

    #expect(profile.profileRevision == 1)
    #expect(profile.lastSuccessfulConnectionAt == nil)
    #expect(
      try JSONDecoder().decode(SSHProfile.self, from: JSONEncoder().encode(profile)) == profile)
  }

  @Test(arguments: [
    SSHYesNo.yes,
    .no,
  ])
  func supportsEveryYesNoOption(value: SSHYesNo) throws {
    _ = try SSHProfileOptions(identitiesOnly: value, permitLocalCommand: value)
  }

  @Test(arguments: [
    SSHAddKeysToAgentValue.yes,
    .no,
    .ask,
    .confirm,
  ])
  func supportsEveryAddKeysToAgentValue(value: SSHAddKeysToAgentValue) throws {
    _ = try SSHProfileOptions(addKeysToAgent: value)
  }

  @Test
  func rejectsInvalidValuesWithoutRetainingMalformedInput() {
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(displayName: " ", address: "host", createdAt: timestamp, updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(displayName: "Host", address: " ", createdAt: timestamp, updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHIdentityFileReference(path: "\0secret")
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHEnvironmentAssignment(name: "BAD=NAME", value: "value")
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfileOptions(permitLocalCommand: .no, localCommand: "echo unsafe")
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: "Host", address: "host\0fragment", createdAt: timestamp, updatedAt: timestamp)
    }
  }

  @Test
  func missingKeysDecodeWithProfileDefaults() throws {
    let data = """
      {
        "id":"11111111-1111-1111-1111-111111111111",
        "displayName":"Host",
        "address":"host.example.com",
        "authenticationMode":"agent_or_default",
        "createdAt":0,
        "updatedAt":0
      }
      """.data(using: .utf8)!

    let profile = try JSONDecoder().decode(SSHProfile.self, from: data)

    #expect(profile.profileRevision == 1)
    #expect(profile.identityFileReferences == [])
    let emptyOptions = try SSHProfileOptions()
    #expect(profile.supportedOptions == emptyOptions)
    #expect(profile.credentialLinks == [])
    #expect(profile.tags == [])
    #expect(profile.isFavorite == false)
  }

  @Test
  func deterministicImportMappingRetainsOrderAndUsesFreshIdentity() throws {
    let provenance = try SSHProfileSourceProvenance(
      sourceID: "user-config",
      hostSelector: "prod-*",
      declaration: try SSHSourceSpan(sourceID: "user-config", startLine: 10, endLine: 16),
      contributingSpans: [try SSHSourceSpan(sourceID: "included", startLine: 2, endLine: 3)],
      importerVersion: 1
    )
    let input = try SSHImportCandidateInput(
      hostSelector: "prod-*",
      hostName: "prod.example.com",
      user: "deploy",
      port: 2222,
      identityFilePaths: ["~/.ssh/first", "~/.ssh/second"],
      options: try SSHProfileOptions(identitiesOnly: .yes),
      provenance: provenance
    )

    let first = try input.makeProfile(id: UUID(), commitTimestamp: timestamp)
    let second = try input.makeProfile(id: UUID(), commitTimestamp: timestamp)

    #expect(first.id != second.id)
    #expect(first.displayName == "prod-*")
    #expect(first.address == "prod.example.com")
    #expect(first.authenticationMode == .interactive)
    #expect(first.identityFileReferences.map(\.path) == ["~/.ssh/first", "~/.ssh/second"])
    #expect(first.credentialLinks.isEmpty)
    #expect(first.sourceProvenance == provenance)
  }

  @Test(arguments: [0, 1, 2])
  func importMapsAuthenticationModeDeterministically(identityCount: Int) throws {
    let input = try SSHImportCandidateInput(
      hostSelector: "host",
      identityFilePaths: (0..<identityCount).map { "~/.ssh/key\($0)" }
    )

    let profile = try input.makeProfile(id: UUID(), commitTimestamp: timestamp)
    let expected: SSHAuthenticationMode =
      identityCount == 0 ? .agentOrDefault : identityCount == 1 ? .identityFile : .interactive
    #expect(profile.authenticationMode == expected)
  }

  @Test
  func duplicateDestinationsAndProvenanceRemainLegal() throws {
    let provenance = try SSHProfileSourceProvenance(
      sourceID: "root-config",
      hostSelector: "host",
      declaration: try SSHSourceSpan(sourceID: "root-config", startLine: 4, endLine: 8),
      importerVersion: 1
    )
    let input = try SSHImportCandidateInput(
      hostSelector: "host",
      hostName: "same.example.com",
      provenance: provenance
    )
    let a = try input.makeProfile(id: UUID(), commitTimestamp: timestamp)
    let b = try input.makeProfile(id: UUID(), commitTimestamp: timestamp)
    #expect(a.address == b.address)
    #expect(a.sourceProvenance == b.sourceProvenance)
    #expect(a.sourceProvenance == provenance)
    #expect(a.id != b.id)
  }

  @Test
  func previewSelectionCanReachZeroAndWarnedCandidatesRequireAcknowledgement() throws {
    let safe = try SSHImportCandidateInput(hostSelector: "safe").makeProfile(
      id: UUID(), commitTimestamp: timestamp)
    let warned = try SSHImportCandidateInput(
      hostSelector: "warned",
      options: try SSHProfileOptions(permitLocalCommand: .yes, localCommand: "echo connected")
    ).makeProfile(id: UUID(), commitTimestamp: timestamp)
    let preview = try SSHImportPreview(
      outcomes: [
        .accepted(try SSHImportAcceptedCandidate(profile: safe)),
        .warned(
          try SSHImportWarnedCandidate(profile: warned, reasonCodes: [.localCommandExecution])),
        .rejected(
          try SSHImportRejection(
            location: try SSHSourceSpan(sourceID: "root", startLine: 9, endLine: 10),
            reasonCodes: [.invalidPort])),
      ]
    )

    #expect(preview.confirmationProfiles(selection: .defaults).map(\.displayName) == ["safe"])
    #expect(preview.confirmationProfiles(selection: try SSHImportSelection()).isEmpty)
    #expect(
      preview.confirmationProfiles(selection: try SSHImportSelection(warnedProfileIDs: [warned.id]))
        .map(\.displayName) == [])
    #expect(
      preview.confirmationProfiles(
        selection: try SSHImportSelection(
          warnedProfileIDs: [warned.id], acknowledgedExecutableRiskProfileIDs: [warned.id])
      ).map(\.displayName) == ["warned"])
  }

  @Test
  func outcomeKindsEnforceExecutableRiskBoundary() throws {
    let safe = try SSHImportCandidateInput(hostSelector: "safe").makeProfile(
      id: UUID(), commitTimestamp: timestamp)
    let executable = try SSHImportCandidateInput(
      hostSelector: "executable",
      options: try SSHProfileOptions(permitLocalCommand: .yes, localCommand: "echo connected")
    ).makeProfile(id: UUID(), commitTimestamp: timestamp)

    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportAcceptedCandidate(profile: executable)
    }
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportWarnedCandidate(profile: safe, reasonCodes: [.localCommandExecution])
    }
  }

  @Test
  func importContractsRoundTripAndReasonCodesAreBounded() throws {
    let rejection = try SSHImportRejection(
      location: try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 2),
      reasonCodes: [.invalidAddress, .unsupportedOption]
    )
    let preview = try SSHImportPreview(outcomes: [.rejected(rejection)])
    let failedPreview = try SSHImportPreview(rootFailure: .unreadableRoot)

    #expect(
      try JSONDecoder().decode(SSHImportPreview.self, from: JSONEncoder().encode(preview))
        == preview)
    #expect(
      try JSONDecoder().decode(SSHImportPreview.self, from: JSONEncoder().encode(failedPreview))
        == failedPreview)
    #expect(rejection.reasonCodes.map(\.rawValue) == ["invalid_address", "unsupported_option"])
    #expect(SSHImportLimits.maxIncludeDepth == 16)
    #expect(SSHImportLimits.maxOccurrences == 256)
    #expect(SSHImportLimits.maxDistinctFiles == 256)
    #expect(SSHImportLimits.maxBytesPerFile == 8 * 1_024 * 1_024)
    #expect(SSHImportLimits.maxEvaluatedBytes == 32 * 1_024 * 1_024)
  }

  @Test
  func invalidStoreResultCarriesOnlyIdentityAndBoundedFieldReasons() throws {
    let profileID = UUID()
    let result = try SSHProfileInvalidResult(
      profileID: profileID,
      reasonCodes: [.emptyAddress, .invalidLocalCommandPolicy]
    )

    #expect(result.profileID == profileID)
    #expect(
      result.reasonCodes.map(\.rawValue) == ["empty_address", "invalid_local_command_policy"])
    #expect(
      try JSONDecoder().decode(SSHProfileInvalidResult.self, from: JSONEncoder().encode(result))
        == result)
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfileInvalidResult(
        profileID: profileID,
        reasonCodes: Array(
          repeating: .emptyAddress, count: SSHProfileLimits.maxFieldReasonCodes + 1))
    }
  }

  @Test
  func profileRejectsInvalidOptionalUsernameAndPort() {
    #expect(throws: SSHProfileValidationError.invalidUsername) {
      try SSHProfile(
        displayName: "Host", address: "host", username: " ", createdAt: timestamp,
        updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.invalidUsername) {
      try SSHProfile(
        displayName: "Host", address: "host", username: "user\0fragment", createdAt: timestamp,
        updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.invalidUsername) {
      try SSHProfile(
        displayName: "Host", address: "host", username: "bad user", createdAt: timestamp,
        updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.invalidPort) {
      try SSHProfile(
        displayName: "Host", address: "host", port: 0, createdAt: timestamp,
        updatedAt: timestamp)
    }
  }

  @Test
  func sourceSpansRejectInvalidIdentityAndLineRanges() {
    #expect(throws: SSHProfileValidationError.invalidSourceIdentity) {
      try SSHSourceSpan(sourceID: " ", startLine: 1, endLine: 1)
    }
    #expect(throws: SSHProfileValidationError.invalidSourceIdentity) {
      try SSHSourceSpan(sourceID: " root ", startLine: 1, endLine: 1)
    }
    #expect(throws: SSHProfileValidationError.invalidSourceIdentity) {
      try SSHSourceSpan(sourceID: "root\0fragment", startLine: 1, endLine: 1)
    }
    #expect(throws: SSHProfileValidationError.invalidSourceSpan) {
      try SSHSourceSpan(sourceID: "root", startLine: 0, endLine: 1)
    }
    #expect(throws: SSHProfileValidationError.invalidSourceSpan) {
      try SSHSourceSpan(sourceID: "root", startLine: 3, endLine: 2)
    }
  }

  @Test
  func provenanceRejectsMismatchesAndUnboundedSpans() throws {
    let declaration = try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 2)
    let span = try SSHSourceSpan(sourceID: "include", startLine: 1, endLine: 1)

    #expect(throws: SSHProfileValidationError.invalidSourceProvenance) {
      try SSHProfileSourceProvenance(
        sourceID: "other", hostSelector: "host", declaration: declaration, importerVersion: 1)
    }
    #expect(throws: SSHProfileValidationError.invalidSourceProvenance) {
      try SSHProfileSourceProvenance(
        sourceID: "root", hostSelector: " ", declaration: declaration, importerVersion: 1)
    }
    #expect(throws: SSHProfileValidationError.invalidSourceProvenance) {
      try SSHProfileSourceProvenance(
        sourceID: "root", hostSelector: "host", declaration: declaration, importerVersion: 0)
    }
    #expect(throws: SSHProfileValidationError.tooManyContributingSpans) {
      try SSHProfileSourceProvenance(
        sourceID: "root",
        hostSelector: "host",
        declaration: declaration,
        contributingSpans: Array(
          repeating: span, count: SSHSourceProvenanceLimits.maxContributingSpans + 1),
        importerVersion: 1
      )
    }

    let repeated = try SSHProfileSourceProvenance(
      sourceID: "root",
      hostSelector: "host",
      declaration: declaration,
      contributingSpans: [span, span],
      importerVersion: 1
    )
    #expect(repeated.contributingSpans == [span, span])
  }

  @Test
  func provenanceRejectsUnboundedOrControlCharacterHostSelectors() throws {
    let declaration = try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 1)

    #expect(throws: SSHProfileValidationError.invalidSourceProvenance) {
      try SSHProfileSourceProvenance(
        sourceID: "root",
        hostSelector: "host\nfragment",
        declaration: declaration,
        importerVersion: 1
      )
    }
    #expect(throws: SSHProfileValidationError.invalidSourceProvenance) {
      try SSHProfileSourceProvenance(
        sourceID: "root",
        hostSelector: String(
          repeating: "h", count: SSHSourceProvenanceLimits.maxHostSelectorLength + 1),
        declaration: declaration,
        importerVersion: 1
      )
    }
  }

  @Test
  func profileValueAndCollectionBoundsRejectOversizedValues() throws {
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: String(repeating: "d", count: SSHProfileLimits.maxDisplayNameLength + 1),
        address: "host", createdAt: timestamp, updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHIdentityFileReference(
        path: String(repeating: "p", count: SSHProfileLimits.maxIdentityPathLength + 1))
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHEnvironmentAssignment(
        name: "NAME",
        value: String(repeating: "v", count: SSHProfileLimits.maxEnvironmentValueLength + 1))
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfileOptions(
        setEnv: Array(
          repeating: try SSHEnvironmentAssignment(name: "NAME", value: "value"),
          count: SSHProfileLimits.maxSetEnvEntries + 1))
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfileOptions(
        permitLocalCommand: .yes,
        localCommand: String(repeating: "c", count: SSHProfileLimits.maxLocalCommandLength + 1))
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: "Host",
        address: "host",
        tags: Array(repeating: "tag", count: SSHProfileLimits.maxTags + 1),
        createdAt: timestamp,
        updatedAt: timestamp
      )
    }
  }

  @Test
  func profileDecodingCannotBypassStringBounds() {
    let oversized = String(repeating: "d", count: SSHProfileLimits.maxDisplayNameLength + 1)
    let data = """
      {"id":"11111111-1111-1111-1111-111111111111","displayName":"\(oversized)","address":"host","authenticationMode":"agent_or_default","createdAt":0,"updatedAt":0}
      """.data(using: .utf8)!

    #expect(throws: SSHProfileValidationError.self) {
      try JSONDecoder().decode(SSHProfile.self, from: data)
    }
  }

  @Test
  func provenanceRejectsUnboundedLinesAndImporterVersion() throws {
    #expect(throws: SSHProfileValidationError.self) {
      try SSHSourceSpan(
        sourceID: "root", startLine: 1, endLine: SSHSourceProvenanceLimits.maxLineNumber + 1)
    }
    let declaration = try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 1)
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfileSourceProvenance(
        sourceID: "root",
        hostSelector: "host",
        declaration: declaration,
        importerVersion: SSHSourceProvenanceLimits.maxImporterVersion + 1
      )
    }
  }

  @Test
  func importOutcomeAndReasonBoundsRejectOversizedValues() throws {
    let span = try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 1)
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportRejection(
        location: span,
        reasonCodes: Array(
          repeating: .invalidAddress, count: SSHImportLimits.maxReasonCodes + 1))
    }
    let rejection = try SSHImportRejection(location: span, reasonCodes: [.invalidAddress])
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportPreview(
        outcomes: Array(
          repeating: .rejected(rejection), count: SSHImportLimits.maxPreviewOutcomes + 1))
    }
  }

  @Test
  func candidateConstructionAndDecodingRejectInvalidState() throws {
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportCandidateInput(hostSelector: " ")
    }
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportCandidateInput(
        hostSelector: "host",
        hostName: String(repeating: "h", count: SSHProfileLimits.maxAddressLength + 1))
    }
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportCandidateInput(hostSelector: "host", port: 0)
    }
    let data = """
      {"hostSelector":"host","identityFilePaths":["\(String(repeating: "p", count: SSHProfileLimits.maxIdentityPathLength + 1))"],"options":{}}
      """.data(using: .utf8)!
    #expect(throws: Error.self) {
      try JSONDecoder().decode(SSHImportCandidateInput.self, from: data)
    }
  }

  @Test
  func selectionRejectsOversizedOverlappingAndInvalidDecodedState() throws {
    let ids = Set((0...SSHImportLimits.maxPreviewOutcomes).map { _ in UUID() })
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportSelection(acceptedProfileIDs: ids)
    }
    let shared = UUID()
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportSelection(
        acceptedProfileIDs: [shared], warnedProfileIDs: [shared],
        acknowledgedExecutableRiskProfileIDs: [shared])
    }
    let data = """
      {"acceptedProfileIDs":["\(shared.uuidString)"],"warnedProfileIDs":[],"acknowledgedExecutableRiskProfileIDs":[],"usesAcceptedDefaults":true}
      """.data(using: .utf8)!
    #expect(throws: SSHImportContractValidationError.self) {
      try JSONDecoder().decode(SSHImportSelection.self, from: data)
    }
  }

  @Test
  func reasonArraysRejectEmptyAndDuplicateCodes() throws {
    let span = try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 1)
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportRejection(location: span, reasonCodes: [])
    }
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportRejection(location: span, reasonCodes: [.invalidAddress, .invalidAddress])
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfileInvalidResult(profileID: UUID(), reasonCodes: [])
    }
  }

  @Test
  func remainingProfileBoundsRejectOversizedValues() throws {
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: "Host",
        address: String(repeating: "a", count: SSHProfileLimits.maxAddressLength + 1),
        createdAt: timestamp, updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: "Host", address: "host",
        username: String(repeating: "u", count: SSHProfileLimits.maxUsernameLength + 1),
        createdAt: timestamp, updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHEnvironmentAssignment(
        name: String(repeating: "N", count: SSHProfileLimits.maxEnvironmentNameLength + 1),
        value: "v")
    }
    let identity = try SSHIdentityFileReference(path: "~/.ssh/key")
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: "Host", address: "host",
        identityFileReferences: Array(
          repeating: identity, count: SSHProfileLimits.maxIdentityReferences + 1),
        createdAt: timestamp, updatedAt: timestamp)
    }
    let link = SSHProfileCredentialLink(
      purpose: .loginPassword, credentialID: SSHCredentialID(UUID()))
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: "Host", address: "host",
        credentialLinks: Array(repeating: link, count: SSHProfileLimits.maxCredentialLinks + 1),
        createdAt: timestamp, updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHProfile(
        displayName: "Host", address: "host",
        tags: [String(repeating: "t", count: SSHProfileLimits.maxTagLength + 1)],
        createdAt: timestamp, updatedAt: timestamp)
    }
    #expect(throws: SSHProfileValidationError.self) {
      try SSHSourceSpan(
        sourceID: String(repeating: "s", count: SSHSourceProvenanceLimits.maxSourceIDLength + 1),
        startLine: 1, endLine: 1)
    }
  }

  @Test
  func rootFailureCannotCoexistWithPreviewOutcomes() throws {
    let span = try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 1)
    let rejection = try SSHImportRejection(location: span, reasonCodes: [.invalidAddress])
    #expect(throws: SSHImportContractValidationError.self) {
      try SSHImportPreview(outcomes: [.rejected(rejection)], rootFailure: .unreadableRoot)
    }

    let invalid = """
      {"outcomes":[{"rejected":{"_0":{"location":{"sourceID":"root","startLine":1,"endLine":1},"reasonCodes":["invalid_address"]}}}],"rootFailure":"unreadable_root"}
      """.data(using: .utf8)!
    #expect(throws: SSHImportContractValidationError.self) {
      try JSONDecoder().decode(SSHImportPreview.self, from: invalid)
    }
  }

  @Test
  func maliciousSelectionPayloadsCannotBypassInvariants() throws {
    let shared = UUID().uuidString
    let oversized = (0...SSHImportLimits.maxPreviewOutcomes).map { _ in UUID().uuidString }
    let payloads: [[String: Any]] = [
      [
        "acceptedProfileIDs": oversized, "warnedProfileIDs": [],
        "acknowledgedExecutableRiskProfileIDs": [], "usesAcceptedDefaults": false,
      ],
      [
        "acceptedProfileIDs": [shared], "warnedProfileIDs": [shared],
        "acknowledgedExecutableRiskProfileIDs": [shared], "usesAcceptedDefaults": false,
      ],
      [
        "acceptedProfileIDs": [], "warnedProfileIDs": [],
        "acknowledgedExecutableRiskProfileIDs": [shared], "usesAcceptedDefaults": false,
      ],
    ]
    for payload in payloads {
      let data = try JSONSerialization.data(withJSONObject: payload)
      #expect(throws: SSHImportContractValidationError.self) {
        try JSONDecoder().decode(SSHImportSelection.self, from: data)
      }
    }
  }

  @Test
  func maliciousReasonPayloadsCannotBypassInvariants() throws {
    let profileID = UUID().uuidString
    for reasons in [
      [], ["empty_address", "empty_address"],
      Array(repeating: "empty_address", count: SSHProfileLimits.maxFieldReasonCodes + 1),
    ] {
      let data = try JSONSerialization.data(withJSONObject: [
        "profileID": profileID, "reasonCodes": reasons,
      ])
      #expect(throws: Error.self) {
        try JSONDecoder().decode(SSHProfileInvalidResult.self, from: data)
      }
    }
    let span: [String: Any] = ["sourceID": "root", "startLine": 1, "endLine": 1]
    for reasons in [
      [], ["invalid_address", "invalid_address"],
      Array(repeating: "invalid_address", count: SSHImportLimits.maxReasonCodes + 1),
    ] {
      let data = try JSONSerialization.data(withJSONObject: [
        "location": span, "reasonCodes": reasons,
      ])
      #expect(throws: Error.self) {
        try JSONDecoder().decode(SSHImportRejection.self, from: data)
      }
    }
    let executable = try SSHImportCandidateInput(
      hostSelector: "host",
      options: try SSHProfileOptions(permitLocalCommand: .yes, localCommand: "echo connected")
    ).makeProfile(id: UUID(), commitTimestamp: timestamp)
    for reasons in [
      [], ["local_command_execution", "local_command_execution"],
      Array(repeating: "local_command_execution", count: SSHImportLimits.maxReasonCodes + 1),
    ] {
      let data = try JSONSerialization.data(withJSONObject: [
        "profile": try JSONSerialization.jsonObject(with: JSONEncoder().encode(executable)),
        "reasonCodes": reasons,
        "selectedByDefault": false,
      ])
      #expect(throws: Error.self) {
        try JSONDecoder().decode(SSHImportWarnedCandidate.self, from: data)
      }
    }
  }

  @Test
  func maliciousProfileOptionAndSourcePayloadsCannotBypassBounds() throws {
    let base: [String: Any] = [
      "id": UUID().uuidString, "displayName": "Host", "address": "host",
      "authenticationMode": "agent_or_default", "createdAt": 0, "updatedAt": 0,
    ]
    let profileMutations: [[String: Any]] = [
      ["address": String(repeating: "a", count: SSHProfileLimits.maxAddressLength + 1)],
      ["username": String(repeating: "u", count: SSHProfileLimits.maxUsernameLength + 1)],
      ["tags": [String(repeating: "t", count: SSHProfileLimits.maxTagLength + 1)]],
      [
        "identityFileReferences": Array(
          repeating: String(repeating: "p", count: SSHProfileLimits.maxIdentityPathLength + 1),
          count: 1)
      ],
    ]
    for mutation in profileMutations {
      let data = try JSONSerialization.data(
        withJSONObject: base.merging(mutation) { _, new in new })
      #expect(throws: Error.self) { try JSONDecoder().decode(SSHProfile.self, from: data) }
    }
    let optionPayloads: [[String: Any]] = [
      [
        "setEnv": [
          [
            "name": String(repeating: "N", count: SSHProfileLimits.maxEnvironmentNameLength + 1),
            "value": "v",
          ]
        ]
      ],
      [
        "setEnv": [
          [
            "name": "NAME",
            "value": String(repeating: "v", count: SSHProfileLimits.maxEnvironmentValueLength + 1),
          ]
        ]
      ],
      [
        "permitLocalCommand": "yes",
        "localCommand": String(repeating: "c", count: SSHProfileLimits.maxLocalCommandLength + 1),
      ],
    ]
    for payload in optionPayloads {
      let data = try JSONSerialization.data(withJSONObject: payload)
      #expect(throws: Error.self) { try JSONDecoder().decode(SSHProfileOptions.self, from: data) }
    }
    let sourcePayloads: [[String: Any]] = [
      [
        "sourceID": String(repeating: "s", count: SSHSourceProvenanceLimits.maxSourceIDLength + 1),
        "startLine": 1, "endLine": 1,
      ],
      ["sourceID": "root", "startLine": 1, "endLine": SSHSourceProvenanceLimits.maxLineNumber + 1],
    ]
    for payload in sourcePayloads {
      let data = try JSONSerialization.data(withJSONObject: payload)
      #expect(throws: Error.self) { try JSONDecoder().decode(SSHSourceSpan.self, from: data) }
    }
    let declaration: [String: Any] = ["sourceID": "root", "startLine": 1, "endLine": 1]
    let provenancePayloads: [[String: Any]] = [
      [
        "sourceID": "root",
        "hostSelector": String(
          repeating: "h", count: SSHSourceProvenanceLimits.maxHostSelectorLength + 1),
        "declaration": declaration, "importerVersion": 1,
      ],
      [
        "sourceID": "root", "hostSelector": "host", "declaration": declaration,
        "importerVersion": SSHSourceProvenanceLimits.maxImporterVersion + 1,
      ],
    ]
    for payload in provenancePayloads {
      let data = try JSONSerialization.data(withJSONObject: payload)
      #expect(throws: Error.self) {
        try JSONDecoder().decode(SSHProfileSourceProvenance.self, from: data)
      }
    }
  }

  @Test
  func profileReadResultRoundTripsValidAndInvalidOutcomes() throws {
    let profile = try SSHProfile(
      displayName: "Host", address: "host", createdAt: timestamp, updatedAt: timestamp)
    let invalid = try SSHProfileInvalidResult(
      profileID: UUID(), reasonCodes: [.emptyAddress])
    let results: [SSHProfileReadResult] = [.valid(profile), .invalid(invalid)]

    for result in results {
      #expect(
        try JSONDecoder().decode(SSHProfileReadResult.self, from: JSONEncoder().encode(result))
          == result)
    }
  }

  @Test
  func maliciousOversizedCollectionsCannotBypassDecodingBounds() throws {
    let base: [String: Any] = [
      "id": UUID().uuidString, "displayName": "Host", "address": "host",
      "authenticationMode": "agent_or_default", "createdAt": 0, "updatedAt": 0,
    ]
    let identity = "~/.ssh/key"
    let credential: [String: Any] = ["credentialID": ["rawValue": UUID().uuidString]]
    let profileCollections: [[String: Any]] = [
      [
        "identityFileReferences": Array(
          repeating: identity, count: SSHProfileLimits.maxIdentityReferences + 1)
      ],
      [
        "credentialLinks": Array(
          repeating: credential, count: SSHProfileLimits.maxCredentialLinks + 1)
      ],
      ["tags": Array(repeating: "tag", count: SSHProfileLimits.maxTags + 1)],
    ]
    for collection in profileCollections {
      let data = try JSONSerialization.data(
        withJSONObject: base.merging(collection) { _, new in new })
      #expect(throws: Error.self) { try JSONDecoder().decode(SSHProfile.self, from: data) }
    }
    let options = try JSONSerialization.data(withJSONObject: [
      "setEnv": Array(
        repeating: ["name": "NAME", "value": "value"],
        count: SSHProfileLimits.maxSetEnvEntries + 1)
    ])
    #expect(throws: Error.self) { try JSONDecoder().decode(SSHProfileOptions.self, from: options) }

    let span: [String: Any] = ["sourceID": "root", "startLine": 1, "endLine": 1]
    let provenance = try JSONSerialization.data(withJSONObject: [
      "sourceID": "root", "hostSelector": "host", "declaration": span,
      "contributingSpans": Array(
        repeating: span, count: SSHSourceProvenanceLimits.maxContributingSpans + 1),
      "importerVersion": 1,
    ])
    #expect(throws: Error.self) {
      try JSONDecoder().decode(SSHProfileSourceProvenance.self, from: provenance)
    }

    let candidate = try JSONSerialization.data(withJSONObject: [
      "hostSelector": "host",
      "identityFilePaths": Array(
        repeating: identity, count: SSHProfileLimits.maxIdentityReferences + 1),
      "options": [:],
    ])
    #expect(throws: Error.self) {
      try JSONDecoder().decode(SSHImportCandidateInput.self, from: candidate)
    }

    let rejection = try SSHImportRejection(
      location: try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 1),
      reasonCodes: [.invalidAddress]
    )
    let outcomeObject = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(SSHImportOutcome.rejected(rejection)))
    let preview = try JSONSerialization.data(withJSONObject: [
      "outcomes": Array(
        repeating: outcomeObject, count: SSHImportLimits.maxPreviewOutcomes + 1)
    ])
    #expect(throws: Error.self) { try JSONDecoder().decode(SSHImportPreview.self, from: preview) }
  }

  @Test
  func previewRejectsDuplicateProfileIdentitiesAcrossOutcomesAndDecode() throws {
    let id = UUID()
    let safe = try SSHProfile(
      id: id, displayName: "Safe", address: "safe", createdAt: timestamp,
      updatedAt: timestamp)
    let executable = try SSHProfile(
      id: id,
      displayName: "Executable",
      address: "executable",
      supportedOptions: try SSHProfileOptions(
        permitLocalCommand: .yes, localCommand: "echo connected"),
      createdAt: timestamp,
      updatedAt: timestamp
    )
    let accepted = try SSHImportAcceptedCandidate(profile: safe)
    let warned = try SSHImportWarnedCandidate(
      profile: executable, reasonCodes: [.localCommandExecution])

    #expect(throws: SSHImportContractValidationError.duplicateProfileIdentity) {
      try SSHImportPreview(outcomes: [.accepted(accepted), .accepted(accepted)])
    }
    #expect(throws: SSHImportContractValidationError.duplicateProfileIdentity) {
      try SSHImportPreview(outcomes: [.accepted(accepted), .warned(warned)])
    }

    let outcome = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(SSHImportOutcome.accepted(accepted)))
    let data = try JSONSerialization.data(withJSONObject: ["outcomes": [outcome, outcome]])
    #expect(throws: SSHImportContractValidationError.duplicateProfileIdentity) {
      try JSONDecoder().decode(SSHImportPreview.self, from: data)
    }
  }

  @Test
  func reasonValidationDistinguishesMalformedFromOverflow() throws {
    let span = try SSHSourceSpan(sourceID: "root", startLine: 1, endLine: 1)
    #expect(throws: SSHImportContractValidationError.invalidReasonCodes) {
      try SSHImportRejection(location: span, reasonCodes: [])
    }
    #expect(throws: SSHImportContractValidationError.tooManyReasonCodes) {
      try SSHImportRejection(
        location: span,
        reasonCodes: Array(
          repeating: .invalidAddress, count: SSHImportLimits.maxReasonCodes + 1))
    }
    #expect(throws: SSHProfileValidationError.invalidReasonCodes) {
      try SSHProfileInvalidResult(profileID: UUID(), reasonCodes: [])
    }
    #expect(throws: SSHProfileValidationError.tooManyFieldReasonCodes) {
      try SSHProfileInvalidResult(
        profileID: UUID(),
        reasonCodes: Array(
          repeating: .emptyAddress, count: SSHProfileLimits.maxFieldReasonCodes + 1))
    }
  }

  @Test
  func emptyProfileOptionsIsCanonicalAndNonthrowing() throws {
    #expect(SSHProfileOptions.empty == (try SSHProfileOptions()))
  }

  @Test
  func coderTransportOptionsRoundTripAndRejectUnsafeValues() throws {
    let command = "/opt/homebrew/bin/coder --global-config \"/Users/me/Library/Application Support/coderv2\" ssh --stdio --disable-autostart=true --hostname-suffix coder %h"
    let options = try SSHProfileOptions(
      proxyCommand: command, connectTimeout: 0, strictHostKeyChecking: .no,
      userKnownHostsFile: "/dev/null", logLevel: .error)
    #expect(try JSONDecoder().decode(SSHProfileOptions.self, from: JSONEncoder().encode(options)) == options)
    #expect(options.proxyCommand == command)
    #expect(options.connectTimeout == 0)
    #expect(throws: SSHProfileValidationError.invalidSupportedOption) {
      try SSHProfileOptions(proxyCommand: "coder ssh\nrm -rf /", connectTimeout: 0)
    }
    #expect(throws: SSHProfileValidationError.invalidSupportedOption) {
      try SSHProfileOptions(connectTimeout: SSHProfileLimits.maxConnectTimeout + 1)
    }
    #expect(try JSONDecoder().decode(SSHProfileOptions.self, from: Data("{}".utf8)) == .empty)
  }
}
