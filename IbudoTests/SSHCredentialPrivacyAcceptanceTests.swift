import XCTest

@MainActor
final class SSHCredentialPrivacyAcceptanceTests: XCTestCase {
  func testCredentialSentinelsStayOutOfProductionFlowsAndForbiddenSurfaces() async throws {
    let evidence = try await SSHCredentialPrivacyAcceptanceHarness.capture()

    XCTAssertEqual(Set(SSHCredentialPrivacySentinels.values).count, 8)
    XCTAssertEqual(evidence.leakedSentinels, [])
    XCTAssertEqual(evidence.observedTransientSentinels, Set(SSHCredentialPrivacySentinels.values))
    XCTAssertEqual(evidence.coveredFlows, Self.requiredFlows)
    XCTAssertEqual(evidence.coveredSurfaceNames, Self.requiredSurfaceNames)
    XCTAssertEqual(evidence.dynamicSurfaceNames, Self.requiredDynamicSurfaceNames)
    XCTAssertEqual(evidence.structuralSurfaceNames, Self.requiredStructuralSurfaceNames)
    XCTAssertEqual(evidence.invalidSurfaceEvidence, [])
    XCTAssertTrue(evidence.pendingDeletionContainsOnlyBoundedState)
    XCTAssertTrue(evidence.disposableStorageRemoved)
    XCTAssertTrue(evidence.actionRequestsAreSecretFree)
    XCTAssertTrue(evidence.diagnosticValuesAreBounded)
    XCTAssertTrue(evidence.secretBearingRequestTypesAreIsolated)
    XCTAssertTrue(evidence.hostedAccessibilityContainsEnteredState)
  }

  func testCredentialPrivacyPolicyCoversProductionCredentialSourcesAndForbiddenSinks() throws {
    let evidence = try SSHCredentialPrivacyAcceptanceHarness.inspectSourcePolicy()
    let exportEvidence = try SSHCredentialPrivacyAcceptanceHarness.inspectExportStructuralProof()

    XCTAssertEqual(
      evidence.inspectedSourceRoots,
      [
        "Ibudo", "IbudoAppShell", "IbudoBrowserRuntime", "IbudoCommands", "IbudoCore",
        "IbudoDiagnostics", "IbudoPaneRuntime", "IbudoServices", "IbudoStorage",
        "IbudoTerminalRuntime",
      ])
    XCTAssertGreaterThanOrEqual(evidence.inspectedSourceCount, 453)
    XCTAssertEqual(exportEvidence.inspectedSourceRoots, evidence.inspectedSourceRoots)
    XCTAssertEqual(exportEvidence.inspectedSourceCount, evidence.inspectedSourceCount)
    XCTAssertEqual(exportEvidence.inspectedSourceFiles, evidence.inspectedSourceFiles)
    XCTAssertTrue(
      exportEvidence.inspectedSourceFiles.contains(where: {
        $0.hasPrefix("IbudoBrowserRuntime/")
      }))
    XCTAssertTrue(
      exportEvidence.inspectedSourceFiles.contains(where: {
        $0.hasPrefix("IbudoDiagnostics/")
      }))
    XCTAssertTrue(
      exportEvidence.inspectedSourceFiles.contains(where: {
        $0.hasPrefix("IbudoPaneRuntime/")
      }))
    XCTAssertTrue(
      exportEvidence.inspectedSourceFiles.contains(where: {
        $0.hasPrefix("IbudoTerminalRuntime/")
      }))
    XCTAssertTrue(
      evidence.inspectedSourceFiles.contains("IbudoDiagnostics/AsyncServiceTraceRecorder.swift"))
    XCTAssertTrue(
      evidence.inspectedSourceFiles.contains(
        "IbudoPaneRuntime/TerminalContext/NvimTerminalContextProviderRegistry.swift"))
    XCTAssertTrue(
      evidence.inspectedSourceFiles.contains(
        "IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter+Configuration.swift"))
    XCTAssertTrue(
      evidence.inspectedSourceFiles.contains(
        "IbudoBrowserRuntime/BrowserExternalNavigationPolicy.swift"))
    XCTAssertEqual(evidence.forbiddenSourceMatches, [])
  }

  func testSourcePolicyFindsMultilineAndIndirectLeaksWithoutFlaggingApprovedBoundaries() {
    let fixtures = [
      "ActionPayload.swift": """
      let payload: ActionPayload = .string(secret)
      """,
      "ApprovedActionSchema.swift": """
      let descriptors = [
        descriptor(
          payloadSchema: ActionPayloadSchema(fields: ["destination": ActionPayloadField(.string)])),
        descriptor(id: SSHSecretInsertionActionID.loginPassword),
      ]
      """,
      "Multiline.swift": """
      let secret = request.mutations.first?.secret?.value
      UserDefaults.standard.set(
        secret,
        forKey: "credential"
      )
      """,
      "Indirect.swift": """
      let secretValue = mutation.secret.value
      let payload = secretValue
      RuntimeTraceRecorder().startSpan(
        name: "credential",
        attributes: ["value": .string(payload)]
      )
      """,
      "Backup.swift": """
      let secret = mutation.secret.value
      backup.write(
        secret
      )
      """,
      "Crash.swift": """
      let secret = mutation.secret.value
      let crashMetadata = [
        "credential": secret
      ]
      """,
      "Export.swift": """
      let secret = mutation.secret.value
      export(
        secret
      )
      """,
      "Log.swift": """
      let secret = mutation.secret.value
      Logger(subsystem: "fixture", category: "credential").info(
        "value \\(secret)"
      )
      """,
      "HelperDefaults.swift": """
      func store(_ value: String) {
        UserDefaults.standard.set(value, forKey: "credential")
      }
      let secret = mutation.secret.value
      store(secret)
      """,
      "HelperLog.swift": """
      func publish(_ value: String) {
        Logger(subsystem: "fixture", category: "credential").info("value \\(value)")
      }
      let secret = mutation.secret.value
      publish(secret)
      """,
      "HelperSQLite.swift": """
      func persist(_ value: String, in database: Database) throws {
        try database.execute(
          sql: "INSERT INTO fixture(value) VALUES (?)",
          arguments: StatementArguments([value])
        )
      }
      let secret = mutation.secret.value
      try persist(secret, in: database)
      """,
      "Closure.swift": """
      let publish = { value in
        UserDefaults.standard.set(value, forKey: "credential")
      }
      let secret = mutation.secret.value
      publish(secret)
      """,
      "MultiHop.swift": """
      func writeTrace(_ value: String) {
        RuntimeTraceRecorder().startSpan(
          name: "credential",
          attributes: ["value": .string(value)]
        )
      }
      func forward(_ input: String) {
        writeTrace(input)
      }
      let secret = mutation.secret.value
      forward(secret)
      """,
      "MultilineAccessibility.swift": """
      let secret = mutation.secret.value
      content.accessibilityValue(
        secret
      )
      """,
      "MultilineSQLite.swift": """
      let secret = mutation.secret.value
      try database.execute(
        sql: "INSERT INTO fixture(value) VALUES (?)",
        arguments: StatementArguments([
          secret
        ])
      )
      """,
      "MultilineUI.swift": """
      let secret = mutation.secret.value
      Text(
        secret
      )
      """,
      "Pasteboard.swift": """
      let secret = mutation.secret.value
      NSPasteboard.general.setString(
        secret,
        forType: .string
      )
      """,
      "Restoration.swift": """
      let secret = mutation.secret.value
      restoration.write(
        secret
      )
      """,
      "Approved.swift": """
      let secret = try SSHCredentialSecret(validating: loginPassword)
      keychain.add(id: credentialID, secret: secret)
      let presentation = editor.accessibilityPresentation
      """,
      "IbudoTerminalRuntime/SSH/SSHProtectedOwnerConnection.swift": Self.serverDeliverySource,
      "OtherSocket.swift": Self.serverDeliverySource,
    ]

    let matches = SSHCredentialPrivacyAcceptanceHarness.inspectSourcePolicy(fixtures: fixtures)

    XCTAssertEqual(
      matches.map(\.file),
      [
        "ActionPayload.swift", "Backup.swift", "Closure.swift", "Crash.swift", "Export.swift",
        "HelperDefaults.swift",
        "HelperLog.swift", "HelperSQLite.swift", "Indirect.swift", "Log.swift",
        "MultiHop.swift", "Multiline.swift", "MultilineAccessibility.swift",
        "MultilineSQLite.swift", "MultilineUI.swift", "OtherSocket.swift", "Pasteboard.swift",
        "Restoration.swift",
      ])

    let approved = "IbudoTerminalRuntime/SSH/SSHProtectedOwnerConnection.swift"
    let write = "let written = Darwin.write("
    let widenedHelpers = [
      Self.serverDeliverySource.replacingOccurrences(of: write, with: "print(data)\n" + write),
      Self.serverDeliverySource.replacingOccurrences(
        of: "offset)\n", with: "offset); print(data)\n"),
      "func store(_ value: Data) { UserDefaults.standard.set(value, forKey: \"frame\") }\n"
        + Self.serverDeliverySource.replacingOccurrences(of: write, with: "store(data)\n" + write),
    ]
    for source in widenedHelpers {
      XCTAssertEqual(
        SSHCredentialPrivacyAcceptanceHarness.inspectSourcePolicy(fixtures: [approved: source])
          .map(\.file), [approved], source)
    }
  }

  private static let serverDeliverySource = """
    func writeFrame(_ data: Data, descriptor: Int32) -> Bool {
      var count = UInt32(data.count).bigEndian
      return data.withUnsafeBytes { bytes in
        let written = Darwin.write(
          descriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
        return written > 0
      }
    }
    func deliver(_ secret: Data) -> SSHSecretDeliveryResult {
      guard Self.writeFrame(secret, descriptor: descriptor) else { return .failedMayBePartial }
      return .delivered
    }
    """

  func testStructuralEvidenceRejectsSharedArtifactsAcrossNamedSurfaces() {
    let shared = Data("same underlying assertion".utf8)
    let fixtures = [
      SSHCredentialPrivacyStructuralFixture(
        name: "backups", provenance: "backup entrypoint", artifacts: [shared]),
      SSHCredentialPrivacyStructuralFixture(
        name: "exports", provenance: "export entrypoint", artifacts: [shared]),
    ]

    XCTAssertEqual(
      SSHCredentialPrivacyAcceptanceHarness.invalidStructuralEvidence(fixtures),
      ["backups", "exports"])
  }

  private static let requiredFlows: Set<String> = [
    "add", "cancel", "duplication", "edit", "failure", "profile deletion failure",
    "purpose deletion", "replacement", "reuse and unshare",
  ]

  private static let requiredSurfaceNames: Set<String> = [
    "action requests", "argv", "backups", "caches", "Codable", "crash metadata",
    "diagnostics", "environment", "exports", "logs", "pasteboard", "restoration",
    "secret-bearing request types", "SQLite/WAL/SHM", "temporary files", "traces",
    "UI accessibility", "UI snapshots", "UserDefaults",
  ]

  private static let requiredDynamicSurfaceNames = requiredSurfaceNames.subtracting(
    requiredStructuralSurfaceNames)

  private static let requiredStructuralSurfaceNames: Set<String> = [
    "backups", "caches", "crash metadata", "exports", "secret-bearing request types",
  ]
}
