import Foundation
import IbudoCore
import Testing

@Suite("SSHCredentialContractSwiftPMTests")
struct SSHCredentialContractSwiftPMTests {
  @Test
  func purposesAndConfiguredPresentationAreClosedAndNonSecret() throws {
    #expect(SSHCredentialPurpose.allCases.map(\.rawValue) == [
      "login_password",
      "private_key_passphrase",
      "administrator_password",
    ])
    let reference = SSHCredentialReference(
      id: SSHCredentialID(UUID()),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    #expect(SSHCredentialPresentation.allCases == [.configured])
    #expect(reference.presentation == .configured)
    #expect(
      try JSONDecoder().decode(
        SSHCredentialReference.self,
        from: JSONEncoder().encode(reference)
      ) == reference)
  }

  @Test
  func secretValidationUsesUTF8BytesAndPreservesWhitespace() throws {
    let whitespace = try SSHCredentialSecret(validating: " \t ")
    #expect(whitespace.value == " \t ")
    #expect(try SSHCredentialSecret(validating: String(repeating: "a", count: 4_096)).value.utf8.count == 4_096)
    #expect(try SSHCredentialSecret(validating: String(repeating: "é", count: 2_048)).value.utf8.count == 4_096)

    #expect(throws: SSHCredentialSecretValidationError.empty) {
      _ = try SSHCredentialSecret(validating: "")
    }
    #expect(throws: SSHCredentialSecretValidationError.tooLarge) {
      _ = try SSHCredentialSecret(validating: String(repeating: "a", count: 4_097))
    }
    #expect(throws: SSHCredentialSecretValidationError.tooLarge) {
      _ = try SSHCredentialSecret(validating: String(repeating: "é", count: 2_049))
    }
    for value in ["before\0after", "before\rafter", "before\nafter"] {
      #expect(throws: SSHCredentialSecretValidationError.forbiddenControlCharacter) {
        _ = try SSHCredentialSecret(validating: value)
      }
    }
  }

  @Test
  func formMutationAcceptsEveryValidIntentFieldCombination() throws {
    let secret = try SSHCredentialSecret(validating: "transient")
    let mutations = try [
      SSHCredentialFormMutation(
        purpose: .loginPassword,
        changeIntent: .preserve
      ),
      SSHCredentialFormMutation(
        purpose: .privateKeyPassphrase,
        changeIntent: .create,
        secret: secret
      ),
      SSHCredentialFormMutation(
        purpose: .administratorPassword,
        changeIntent: .replace,
        secret: secret
      ),
      SSHCredentialFormMutation(
        purpose: .privateKeyPassphrase,
        changeIntent: .remove
      ),
    ]

    #expect(mutations.map(\.changeIntent) == [.preserve, .create, .replace, .remove])
    #expect(mutations.map(\.secret) == [nil, secret, secret, nil])
  }

  @Test
  func invalidIntentFieldCombinationsCannotEnterCoordinationRequests() throws {
    let secret = try SSHCredentialSecret(validating: "transient")
    let invalidRows: [(
      intent: SSHCredentialChangeIntent,
      secret: SSHCredentialSecret?
    )] = [
      (.preserve, secret),
      (.create, nil),
      (.replace, nil),
      (.remove, secret),
    ]

    for row in invalidRows {
      #expect(throws: SSHCredentialFormMutationError.invalidCombination) {
        let mutation = try SSHCredentialFormMutation(
          purpose: .loginPassword,
          changeIntent: row.intent,
          secret: row.secret
        )
        _ = try SSHCredentialCoordinationRequest(mutations: [mutation])
      }
    }
  }

  @Test
  func mutationRequestsRemainEphemeralAndDeletionCleanupStaysNonSecret() throws {
    let secret = try SSHCredentialSecret(validating: "transient")
    let mutation = try SSHCredentialFormMutation(
      purpose: .loginPassword,
      changeIntent: .replace,
      secret: secret
    )
    let request = try SSHCredentialCoordinationRequest(mutations: [mutation])

    #expect(!isCodable(SSHCredentialSecret.self))
    #expect(!isCodable(SSHCredentialFormMutation.self))
    #expect(!isCodable(SSHCredentialCoordinationRequest.self))
    #expect(!isCustomStringConvertible(SSHCredentialSecret.self))
    #expect(!isCustomStringConvertible(SSHCredentialFormMutation.self))
    #expect(!isCustomStringConvertible(SSHCredentialCoordinationRequest.self))
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let contractPaths = [
      "IbudoCore/Actions/ActionContracts.swift",
      "Ibudo/SessionPayloads.swift",
    ]
    let ephemeralTypeNames = [
      "SSHCredentialSecret",
      "SSHCredentialFormMutation",
      "SSHCredentialCoordinationRequest",
    ]
    for path in contractPaths {
      let source = try String(
        contentsOf: repositoryRoot.appendingPathComponent(path),
        encoding: .utf8
      )
      for typeName in ephemeralTypeNames {
        #expect(!source.contains(typeName), "\(typeName) must remain outside \(path)")
      }
    }
    #expect(request.mutations.map(\.purpose) == [.loginPassword])

    let credentialID = SSHCredentialID(UUID())
    let deletion = try SSHCredentialDeletionCleanupWork(credentialIDs: [credentialID])
    #expect(deletion.credentialIDs == [credentialID])
  }

  @Test
  func deletionCleanupWorkRequiresUniqueBoundedCredentialIDs() throws {
    let credentialIDs = (0..<SSHCredentialPurpose.allCases.count).map { _ in
      SSHCredentialID(UUID())
    }

    let empty = try SSHCredentialDeletionCleanupWork(credentialIDs: [])
    let boundary = try SSHCredentialDeletionCleanupWork(credentialIDs: credentialIDs)

    #expect(empty.credentialIDs.isEmpty)
    #expect(boundary.credentialIDs == credentialIDs)
    #expect(throws: SSHCredentialDeletionCleanupWorkError.duplicateCredentialID) {
      _ = try SSHCredentialDeletionCleanupWork(
        credentialIDs: [credentialIDs[0], credentialIDs[0]]
      )
    }
    #expect(throws: SSHCredentialDeletionCleanupWorkError.tooManyCredentialIDs) {
      _ = try SSHCredentialDeletionCleanupWork(
        credentialIDs: credentialIDs + [SSHCredentialID(UUID())]
      )
    }
  }

  @Test
  func coreContractContainsNoObsoleteCredentialPolicyAPI() throws {
    let source = try String(contentsOfFile: contractSourcePath(), encoding: .utf8)
    let obsoletePolicySymbols = [
      "SSHCredentialProtection" + "Policy",
      "declaredProtection" + "Policy",
      "protection" + "Policy",
      "update" + "Policy",
      "Policy" + "Reconciliation",
      "availableWhile" + "Unlocked",
    ]

    for symbol in obsoletePolicySymbols {
      #expect(!source.contains(symbol), "Core credential contract must not contain \(symbol)")
    }
  }

  @Test
  func coreContractContainsNoCredentialPresenceClaims() throws {
    let source = try String(contentsOfFile: contractSourcePath(), encoding: .utf8)
    let obsoletePresenceSymbols = [
      "SSHCredential" + "Presence",
      "SSHCredential" + "Status",
      "savedIn" + "Keychain",
      "missingOn" + "ThisMac",
      "saved_in_" + "keychain",
      "missing_on_" + "this_mac",
    ]

    for symbol in obsoletePresenceSymbols {
      #expect(!source.contains(symbol), "Core credential contract must not contain \(symbol)")
    }
  }

  @Test
  func boundedOutcomesHaveExactlyTheApprovedVocabulary() {
    #expect(SSHCredentialOutcome.allCases.map(\.rawValue) == [
      "saved",
      "preserved",
      "cancelled",
      "authentication_denied",
      "keychain_locked",
      "item_missing",
      "stale_profile",
      "profile_save_failed",
      "keychain_cleanup_failed",
      "failed",
    ])
  }

  @Test
  func coordinationResultRequiresOneOutcomeForEveryTouchedPurpose() throws {
    let mixed = try SSHCredentialCoordinationResult(
      outcome: .profileSaveFailed,
      profileLinksCommitted: false,
      cleanupOutcome: .keychainCleanupFailed,
      touchedPurposes: [.loginPassword, .privateKeyPassphrase, .administratorPassword],
      purposeOutcomes: [
        SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .saved),
        SSHCredentialPurposeOutcome(purpose: .privateKeyPassphrase, outcome: .authenticationDenied),
        SSHCredentialPurposeOutcome(purpose: .administratorPassword, outcome: .preserved),
      ]
    )

    #expect(mixed.outcome == .profileSaveFailed)
    #expect(!mixed.profileLinksCommitted)
    #expect(mixed.cleanupOutcome == .keychainCleanupFailed)
    #expect(mixed.purposeOutcomes.map(\.outcome) == [.saved, .authenticationDenied, .preserved])

    #expect(throws: SSHCredentialCoordinationResultError.duplicatePurposeOutcome) {
      _ = try SSHCredentialCoordinationResult(
        outcome: .failed,
        profileLinksCommitted: false,
        touchedPurposes: [.loginPassword],
        purposeOutcomes: [
          SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .failed),
          SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .failed),
        ]
      )
    }
    #expect(throws: SSHCredentialCoordinationResultError.missingPurposeOutcome) {
      _ = try SSHCredentialCoordinationResult(
        outcome: .failed,
        profileLinksCommitted: false,
        touchedPurposes: [.loginPassword, .privateKeyPassphrase],
        purposeOutcomes: [SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .failed)]
      )
    }
    #expect(throws: SSHCredentialCoordinationResultError.outcomeForUntouchedPurpose) {
      _ = try SSHCredentialCoordinationResult(
        outcome: .failed,
        profileLinksCommitted: false,
        touchedPurposes: [.loginPassword],
        purposeOutcomes: [
          SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .failed),
          SSHCredentialPurposeOutcome(purpose: .privateKeyPassphrase, outcome: .failed),
        ]
      )
    }
    #expect(throws: SSHCredentialCoordinationResultError.duplicateTouchedPurpose) {
      _ = try SSHCredentialCoordinationResult(
        outcome: .failed,
        profileLinksCommitted: false,
        touchedPurposes: [.loginPassword, .loginPassword],
        purposeOutcomes: [SSHCredentialPurposeOutcome(purpose: .loginPassword, outcome: .failed)]
      )
    }
    #expect(throws: SSHCredentialCoordinationResultError.tooManyPurposes) {
      _ = try SSHCredentialCoordinationResult(
        outcome: .failed,
        profileLinksCommitted: false,
        touchedPurposes: [
          .loginPassword, .privateKeyPassphrase, .administratorPassword, .loginPassword,
        ],
        purposeOutcomes: []
      )
    }
  }
}

private func isCodable<T>(_: T.Type) -> Bool { false }
private func isCodable<T: Codable>(_: T.Type) -> Bool { true }
private func isCustomStringConvertible<T>(_: T.Type) -> Bool { false }
private func isCustomStringConvertible<T: CustomStringConvertible>(_: T.Type) -> Bool { true }

private func contractSourcePath() -> String {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("IbudoCore/SSH/SSHCredentialContracts.swift")
    .path
}
