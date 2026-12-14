import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHSecretInsertionRuntimeCompositionTests: XCTestCase {
  func testOwnerLinkRemovedAfterAvailabilityRefusesBeforeKeychainRetrieval() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    var ownerLinks = fixture.links
    let composition = fixture.makeComposition(verifyCredentialLink: { target in
      ownerLinks.contains { $0.purpose == target.purpose && $0.credentialID == target.credentialID }
    })
    XCTAssertEqual(composition.availability(.loginPassword), .available)
    ownerLinks.removeAll()
    XCTAssertEqual(composition.availability(.loginPassword), .available)

    let outcome = await composition.execute(.loginPassword)

    XCTAssertEqual(outcome, .unavailable)
    XCTAssertTrue(fixture.retrievedCredentialIDs.values.isEmpty)
    XCTAssertTrue(fixture.deliveries.isEmpty)
  }

  func testProtectedPreflightRejectionDoesNotRetrieveOrDeliver() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    let composition = fixture.makeComposition(prepareDelivery: { _, _, _ in nil })
    let outcome = await composition.execute(.loginPassword)
    XCTAssertEqual(outcome, .unavailable)
    XCTAssertTrue(fixture.retrievedCredentialIDs.values.isEmpty)
    XCTAssertTrue(fixture.deliveries.isEmpty)
  }

  func testFocusChangeDuringProtectedPreflightCancelsBeforeRetrieval() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    var cancelled = false
    let composition = fixture.makeComposition(prepareDelivery: { _, _, _ in
      fixture.focusRealized = false
      return SSHSecretInsertionPreparedDelivery(
        deliver: { _ in
          XCTFail("Stale focus must not deliver")
          return .delivered
        },
        cancel: { cancelled = true })
    })
    let outcome = await composition.execute(.loginPassword)
    XCTAssertEqual(outcome, .unavailable)
    XCTAssertTrue(fixture.retrievedCredentialIDs.values.isEmpty)
    XCTAssertTrue(cancelled)
  }

  func testProtectedDeliveryIsPreparedBeforeRetrievalAndCancelledAfterward() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    var events: [String] = []
    fixture.postRetrievalMutation = { events.append("retrieved") }
    let composition = fixture.makeComposition(prepareDelivery: { _, _, _ in
      events.append("prepared")
      return SSHSecretInsertionPreparedDelivery(
        deliver: { bytes in
          XCTAssertEqual(bytes, fixture.secret)
          events.append("delivered")
          return .delivered
        },
        cancel: { events.append("cancelled") })
    })
    let outcome = await composition.execute(.loginPassword)
    XCTAssertEqual(outcome, .inserted)
    XCTAssertEqual(events, ["prepared", "retrieved", "delivered", "cancelled"])
  }

  func testPreDispatchUnavailableResultEmitsOneBoundedDiagnostic() throws {
    let diagnostics = SSHSecretInsertionLockedValues<[String: String]>()

    let result = SSHSecretInsertionFeedback.preDispatchUnavailableResult(
      actionID: SSHSecretInsertionActionID.loginPassword,
      diagnostics: diagnostics.append)

    XCTAssertEqual(
      SSHSecretInsertionFeedback.message(for: result),
      "SSH secret insertion is unavailable in the current context. Nothing was delivered.")
    XCTAssertEqual(diagnostics.values.count, 1)
    let fields = try XCTUnwrap(diagnostics.values.first)
    XCTAssertEqual(
      Set(fields.keys),
      ["operation_family", "outcome", "duration_bucket"])
    XCTAssertEqual(fields["operation_family"], "ssh_secret_insertion")
    XCTAssertEqual(fields["outcome"], "unavailable")
    XCTAssertEqual(fields["duration_bucket"], "under_100_milliseconds")
  }

  func testInitialCrossWindowFocusRejectsWithoutRetrieval() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    fixture.activeWindowIdentity = NSObject()
    let composition = fixture.makeComposition()

    XCTAssertNotEqual(composition.availability(.loginPassword), .available)
    let outcome = await composition.execute(.loginPassword)
    XCTAssertEqual(outcome, .unavailable)
    XCTAssertTrue(fixture.retrievedCredentialIDs.values.isEmpty)
    XCTAssertTrue(fixture.deliveries.isEmpty)
  }

  func testProductionShapedTargetIsCapturedAndDeliveredExactly() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    let composition = fixture.makeComposition()

    XCTAssertEqual(composition.availability(.loginPassword), .available)
    let outcome = await composition.execute(.loginPassword)
    XCTAssertEqual(outcome, .inserted)
    XCTAssertEqual(fixture.retrievedCredentialIDs.values, [fixture.credentialID])
    XCTAssertEqual(
      fixture.deliveries,
      [
        .init(
          paneContentID: fixture.paneContentID,
          generation: fixture.generation,
          bytes: fixture.secret)
      ])
  }

  func testEveryInvalidInitialCaptureRejectsWithoutRetrieval() async {
    let cases: [(String, (SSHSecretInsertionRuntimeCompositionFixture) -> Void)] = [
      ("inactive_app", { $0.hasWindow = false }),
      (
        "wrong_key_window",
        {
          $0.activeWindowIdentity = NSObject()
        }
      ),
      ("modal_takeover", { $0.windowEligible = false }),
      ("selected_not_keyboard_owner", { $0.keyboardOwnerPaneID = "selected-pane" }),
      ("missing_owner", { $0.paneIdentity = nil }),
      ("local_terminal", { $0.paneIdentity = .localTerminal }),
      ("missing_profile", { $0.profileState = .missing }),
      ("invalid_profile", { $0.profileState = .invalid }),
      ("missing_lifecycle", { $0.processState = nil }),
      (
        "non_running_lifecycle",
        { fixture in
          fixture.processState = .init(generation: fixture.generation, acceptsSecret: false)
        }
      ),
      ("unrealized_focus", { $0.focusRealized = false }),
      ("unsupported_runtime", { $0.deliverySupported = false }),
      ("missing_link", { $0.links = [] }),
      (
        "wrong_purpose_link",
        { fixture in
          fixture.links = [
            .init(purpose: .privateKeyPassphrase, credentialID: fixture.credentialID)
          ]
        }
      ),
      ("duplicate_link", { fixture in fixture.links.append(fixture.links[0]) }),
      ("invalid_link_metadata", { $0.linkReadFails = true }),
    ]

    for (name, mutate) in cases {
      let fixture = SSHSecretInsertionRuntimeCompositionFixture()
      mutate(fixture)
      let composition = fixture.makeComposition()

      XCTAssertNotEqual(composition.availability(.loginPassword), .available, name)
      let outcome = await composition.execute(.loginPassword)
      XCTAssertEqual(outcome, .unavailable, name)
      XCTAssertTrue(fixture.retrievedCredentialIDs.values.isEmpty, name)
      XCTAssertTrue(fixture.deliveries.isEmpty, name)
    }
  }

  func testInFlightSameGenerationIsUnavailableAndDoesNotRetrieveTwice() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    let gate = SSHSecretInsertionAsyncGate()
    let composition = fixture.makeComposition(
      scheduler: SSHSecretRetrievalScheduler(run: { operation in
        let result = operation()
        await gate.wait()
        return result
      }))

    let first = Task { await composition.execute(.loginPassword) }
    await gate.waitUntilEntered()

    XCTAssertNotEqual(composition.availability(.loginPassword), .available)
    let secondOutcome = await composition.execute(.loginPassword)
    XCTAssertEqual(secondOutcome, .unavailable)
    XCTAssertEqual(fixture.retrievedCredentialIDs.values.count, 1)

    await gate.open()
    let firstOutcome = await first.value
    XCTAssertEqual(firstOutcome, .inserted)
  }

  func testPostRetrievalAuthoritativeRacesReturnUnavailableWithoutDelivery() async {
    let replacementCredentialID = SSHCredentialID(UUID())
    let replacementGeneration = SSHProcessGeneration()
    let replacementProfileID = UUID()
    let cases: [(String, (SSHSecretInsertionRuntimeCompositionFixture) -> Void)] = [
      ("app_or_window_lost", { $0.hasWindow = false }),
      ("modal_takeover", { $0.windowEligible = false }),
      ("workspace_changed", { $0.workspaceID = "new-workspace" }),
      ("tab_changed", { $0.tabID = "new-tab" }),
      ("keyboard_owner_changed", { $0.keyboardOwnerPaneID = "other-pane" }),
      ("pane_closed", { $0.paneIdentity = nil }),
      ("profile_identity_changed", { $0.paneIdentity = .profile(replacementProfileID) }),
      ("profile_deleted", { $0.profileState = .missing }),
      ("profile_invalidated", { $0.profileState = .invalid }),
      ("link_removed", { $0.links = [] }),
      (
        "link_replaced",
        { fixture in
          fixture.links = [.init(purpose: .loginPassword, credentialID: replacementCredentialID)]
        }
      ),
      ("metadata_invalid", { $0.linkReadFails = true }),
      (
        "process_exited",
        { fixture in
          fixture.processState = .init(generation: fixture.generation, acceptsSecret: false)
        }
      ),
      (
        "process_reconnected",
        { fixture in
          fixture.processState = .init(generation: replacementGeneration, acceptsSecret: true)
        }
      ),
      ("focus_lost", { $0.focusRealized = false }),
      ("runtime_support_lost", { $0.deliverySupported = false }),
    ]

    for (name, mutate) in cases {
      let fixture = SSHSecretInsertionRuntimeCompositionFixture()
      fixture.postRetrievalMutation = { mutate(fixture) }
      let composition = fixture.makeComposition()

      let outcome = await composition.execute(.loginPassword)
      XCTAssertEqual(outcome, .unavailable, name)
      XCTAssertEqual(fixture.retrievedCredentialIDs.values, [fixture.credentialID], name)
      XCTAssertTrue(fixture.deliveries.isEmpty, name)
    }

    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    let capturedWindowIdentity = SSHSecretInsertionWeakBox(fixture.activeWindowIdentity)
    let replacementWindowIdentity = NSObject()
    fixture.postRetrievalMutation = {
      fixture.activeWindowIdentity = replacementWindowIdentity
      XCTAssertNotNil(capturedWindowIdentity.value)
    }

    let outcome = await fixture.makeComposition().execute(.loginPassword)
    XCTAssertEqual(outcome, .unavailable, "window_changed")
    XCTAssertEqual(fixture.retrievedCredentialIDs.values, [fixture.credentialID])
    XCTAssertTrue(fixture.deliveries.isEmpty)
    XCTAssertNil(capturedWindowIdentity.value)
  }

  func testUnrelatedProfileRevisionIsNotPartOfTargetRevalidation() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    fixture.postRetrievalMutation = { fixture.unrelatedProfileRevision += 1 }

    let outcome = await fixture.makeComposition().execute(.loginPassword)
    XCTAssertEqual(outcome, .inserted)
    XCTAssertEqual(fixture.deliveries.count, 1)
  }

  func testTransientFocusTransitionWithExactTargetRestoredStillInserts() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    fixture.postRetrievalMutation = {
      let windowIdentity = fixture.activeWindowIdentity
      fixture.activeWindowIdentity = NSObject()
      fixture.activeWindowIdentity = windowIdentity
    }

    let outcome = await fixture.makeComposition().execute(.loginPassword)

    XCTAssertEqual(outcome, .inserted)
    XCTAssertEqual(fixture.deliveries.count, 1)
  }

  func testTransientPurposeLinkRemovalWithExactLinkRestoredStillInserts() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    fixture.postRetrievalMutation = {
      let link = fixture.links
      fixture.links = []
      fixture.links = link
    }

    let outcome = await fixture.makeComposition().execute(.loginPassword)

    XCTAssertEqual(outcome, .inserted)
    XCTAssertEqual(fixture.deliveries.count, 1)
  }

  func testPostRetrievalReadinessRestoresExactTargetBeforeRevalidation() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    fixture.postRetrievalMutation = { fixture.hasWindow = false }
    let composition = fixture.makeComposition(
      awaitPostRetrievalReadiness: {
        fixture.hasWindow = true
        return true
      })

    let outcome = await composition.execute(.loginPassword)

    XCTAssertEqual(outcome, .inserted)
    XCTAssertEqual(fixture.deliveries.count, 1)
  }

  func testPostRetrievalReadinessTimeoutDoesNotDeliver() async {
    let fixture = SSHSecretInsertionRuntimeCompositionFixture()
    fixture.postRetrievalMutation = { fixture.hasWindow = false }
    let composition = fixture.makeComposition(
      awaitPostRetrievalReadiness: { false })

    let outcome = await composition.execute(.loginPassword)

    XCTAssertEqual(outcome, .unavailable)
    XCTAssertTrue(fixture.deliveries.isEmpty)
  }

  func testAvailabilityDistinguishesConfigurationAndProfileFailures() async throws {
    let missingLink = SSHSecretInsertionRuntimeCompositionFixture()
    missingLink.links = []
    let missingLinkAvailability = missingLink.makeComposition().availability(.loginPassword)
    XCTAssertEqual(
      missingLinkAvailability,
      .unavailable(
        ActionUnavailable(
          reason: "This SSH secret is not configured for the focused profile.",
          diagnosticCode: "ssh_secret_insertion_not_configured")))

    let missingProfile = SSHSecretInsertionRuntimeCompositionFixture()
    missingProfile.profileState = .missing
    let handlers = missingProfile.makeComposition().actionHandlers()
    XCTAssertEqual(
      handlers.loginPasswordAvailability(
        ActionRequest(id: SSHSecretInsertionActionID.loginPassword),
        ActionContextSnapshot()),
      .unavailable(
        ActionUnavailable(
          reason: "The focused SSH profile is unavailable.",
          diagnosticCode: "ssh_secret_insertion_profile_unavailable")))
    let result = try await handlers.insertLoginPassword(
      ActionRequest(id: SSHSecretInsertionActionID.loginPassword),
      ActionContextSnapshot(),
      .none,
      { operation in operation() })
    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "The focused SSH profile is unavailable.",
          diagnosticCode: "ssh_secret_insertion_profile_unavailable")))
  }

  func testTerminalDeliveryResultsMapWithoutRetry() async {
    let cases: [(SSHSecretDeliveryResult, SSHSecretInsertionOutcome)] = [
      (.delivered, .inserted),
      (.unavailable, .unavailable),
      (.failedBeforeDelivery, .deliveryFailed),
      (.failedMayBePartial, .deliveryFailed),
    ]

    for (deliveryResult, expected) in cases {
      let fixture = SSHSecretInsertionRuntimeCompositionFixture()
      fixture.deliveryResult = deliveryResult

      let outcome = await fixture.makeComposition().execute(.loginPassword)
      XCTAssertEqual(outcome, expected)
      XCTAssertEqual(fixture.deliveries.count, 1)
      XCTAssertEqual(fixture.retrievedCredentialIDs.values.count, 1)
    }

    let failureActionID = SSHSecretInsertionActionID.loginPassword
    let ordinaryFixture = SSHSecretInsertionRuntimeCompositionFixture()
    ordinaryFixture.deliveryResult = .failedBeforeDelivery
    let ordinaryResult = try? await ordinaryFixture.makeComposition().actionHandlers()
      .insertLoginPassword(
        ActionRequest(id: failureActionID),
        ActionContextSnapshot(),
        .none,
        { operation in operation() })
    XCTAssertEqual(
      ordinaryResult,
      .unavailable(
        ActionUnavailable(
          reason: "SSH secret delivery did not start. Nothing was delivered.",
          diagnosticCode: "ssh_secret_insertion_delivery_failed")))

    let partialFixture = SSHSecretInsertionRuntimeCompositionFixture()
    partialFixture.deliveryResult = .failedMayBePartial
    let partialResult = try? await partialFixture.makeComposition().actionHandlers()
      .insertLoginPassword(
        ActionRequest(id: failureActionID),
        ActionContextSnapshot(),
        .none,
        { operation in operation() })
    XCTAssertEqual(
      partialResult,
      .unavailable(
        ActionUnavailable(
          reason:
            "SSH secret delivery may be incomplete. Inspect or clear terminal input before deliberately trying again.",
          diagnosticCode: "ssh_secret_insertion_delivery_failed")))
  }
}

@MainActor
extension SSHSecretInsertionRuntimeCompositionTests {
  func testManagedPaneOffersLoginSecretsWhileAuthenticatingAndAdministratorWhenConnected()
    async throws
  {
    let pane = try ManagedSecretPane()
    let composition = pane.makeComposition()
    let fixture = pane.fixture
    let notConnected = ActionAvailability.unavailable(
      ActionUnavailable(
        reason: "Insert the administrator password after SSH has connected.",
        diagnosticCode: "ssh_secret_insertion_not_connected"))
    let notAuthenticating = ActionAvailability.unavailable(
      ActionUnavailable(
        reason: "Insert this secret while SSH is asking for it during login.",
        diagnosticCode: "ssh_secret_insertion_not_authenticating"))

    try pane.apply("authenticating")
    XCTAssertEqual(composition.availability(.loginPassword), .available)
    XCTAssertEqual(composition.availability(.privateKeyPassphrase), .available)
    XCTAssertEqual(composition.availability(.administratorPassword), notConnected)
    let loginOutcome = await composition.execute(.loginPassword)
    XCTAssertEqual(loginOutcome, .inserted)
    XCTAssertEqual(
      fixture.deliveries,
      [
        .init(
          paneContentID: fixture.paneContentID,
          generation: SSHProcessGeneration(managed: pane.resource),
          bytes: fixture.secret)
      ])

    try pane.apply("connected")
    XCTAssertEqual(composition.availability(.loginPassword), notAuthenticating)
    XCTAssertEqual(composition.availability(.privateKeyPassphrase), notAuthenticating)
    XCTAssertEqual(composition.availability(.administratorPassword), .available)
    let administratorOutcome = await composition.execute(.administratorPassword)
    XCTAssertEqual(administratorOutcome, .inserted)
    XCTAssertEqual(fixture.deliveries.count, 2)

    let retrievals = fixture.retrievedCredentialIDs.values.count
    let refusedOutcome = await composition.execute(.loginPassword)
    XCTAssertEqual(refusedOutcome, .unavailable)
    XCTAssertEqual(fixture.retrievedCredentialIDs.values.count, retrievals)
    XCTAssertEqual(fixture.deliveries.count, 2)
  }

  func testManagedPaneConnectingDuringRetrievalRefusesLoginDelivery() async throws {
    let pane = try ManagedSecretPane()
    let fixture = pane.fixture
    try pane.apply("authenticating")
    fixture.postRetrievalMutation = { try? pane.apply("connected") }

    let outcome = await pane.makeComposition().execute(.loginPassword)

    XCTAssertEqual(outcome, .unavailable)
    XCTAssertEqual(fixture.retrievedCredentialIDs.values, [fixture.credentialID])
    XCTAssertTrue(fixture.deliveries.isEmpty)
  }
}

/// A managed SSH pane in a real registry, wired to the composition through its live functions.
@MainActor
private final class ManagedSecretPane {
  let fixture = SSHSecretInsertionRuntimeCompositionFixture()
  let registry = TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
  let owner = ServerIdentity(serverID: "owner", epoch: "epoch")
  let resource: ServerSSHConnectionResource

  init() throws {
    let resourceJSON = """
      {"owner":{"serverID":"owner","epoch":"epoch"},"connectionID":"connection",
      "generation":"generation","terminalID":"terminal","profileID":"profile","profileRevision":1}
      """
    resource = try JSONDecoder().decode(
      ServerSSHConnectionResource.self, from: Data(resourceJSON.utf8))
    let identity = try SSHPaneLaunchIdentity(
      profile: SSHProfile(
        displayName: "Example", address: "example.com", createdAt: Date(), updatedAt: Date()))
    _ = registry.prepareManagedSSHTerminal(
      ManagedSSHTerminalPreparationRequest(
        workspaceTabID: fixture.tabID, paneContentID: fixture.paneContentID, paneIndex: 0,
        launchIdentity: identity, resource: resource, effectiveConfiguration: nil))
    fixture.links = [
      .init(purpose: .loginPassword, credentialID: fixture.credentialID),
      .init(purpose: .privateKeyPassphrase, credentialID: SSHCredentialID(UUID())),
      .init(purpose: .administratorPassword, credentialID: SSHCredentialID(UUID())),
    ]
  }

  func apply(_ state: String) throws {
    let snapshot = try JSONDecoder().decode(
      ServerSSHConnectionSnapshot.self,
      from: Data(
        """
        {"resource":{"owner":{"serverID":"owner","epoch":"epoch"},"connectionID":"connection",
        "generation":"generation","terminalID":"terminal","profileID":"profile","profileRevision":1},
        "state":"\(state)","closed":false}
        """.utf8))
    registry.applyManagedSSHConnection(snapshot, for: fixture.paneContentID)
  }

  func makeComposition() -> SSHSecretInsertionRuntimeComposition {
    fixture.makeComposition(
      processSnapshot: { [registry] paneID, purpose in
        SSHSecretInsertionRuntimeComposition.processState(
          registry: registry, paneID: paneID, purpose: purpose)
      },
      supportsDelivery: { [registry, owner] paneID, generation, purpose in
        SSHSecretInsertionRuntimeComposition.supportsDelivery(
          registry: registry, localOwner: owner, paneID: paneID, generation: generation,
          purpose: purpose)
      })
  }
}

@MainActor
private final class SSHSecretInsertionRuntimeCompositionFixture: @unchecked Sendable {
  struct Delivery: Equatable {
    let paneContentID: PaneContentID
    let generation: SSHProcessGeneration
    let bytes: Data
  }

  let paneContentID: PaneContentID = "ssh-pane"
  let profileID = UUID()
  let credentialID = SSHCredentialID(UUID())
  let generation = SSHProcessGeneration()
  let secret = Data("secret-value".utf8)
  weak var terminalHostWindowIdentity: AnyObject?
  var activeWindowIdentity: AnyObject
  var workspaceID: WorkspaceID = "ssh-workspace"
  var tabID: WorkspaceTabID = "ssh-tab"
  var keyboardOwnerPaneID: PaneContentID = "ssh-pane"
  var hasWindow = true
  var windowEligible = true
  var paneIdentity: SSHSecretInsertionPaneIdentity?
  var profileState: SSHSecretInsertionProfileState = .valid
  var links: [SSHSecretInsertionCredentialLink]
  var linkReadFails = false
  var processState: SSHSecretInsertionProcessState?
  var focusRealized = true
  var deliverySupported = true
  var deliveryResult: SSHSecretDeliveryResult = .delivered
  var postRetrievalMutation: (@MainActor () -> Void)?
  var unrelatedProfileRevision = 1
  let retrievedCredentialIDs = SSHSecretInsertionLockedValues<SSHCredentialID>()
  var deliveries: [Delivery] = []

  init() {
    let windowIdentity = NSObject()
    activeWindowIdentity = windowIdentity
    terminalHostWindowIdentity = windowIdentity
    paneIdentity = .profile(profileID)
    links = [.init(purpose: .loginPassword, credentialID: credentialID)]
    processState = .init(generation: generation, acceptsSecret: true)
  }

  func makeComposition(
    scheduler: SSHSecretRetrievalScheduler? = nil,
    prepareDelivery:
      (
        @MainActor (PaneContentID, SSHProcessGeneration, SSHCredentialPurpose) async ->
          SSHSecretInsertionPreparedDelivery?
      )? = nil,
    verifyCredentialLink: (@MainActor (SSHSecretInsertionTarget) async -> Bool)? = nil,
    processSnapshot:
      (@MainActor (PaneContentID, SSHCredentialPurpose) -> SSHSecretInsertionProcessState?)? = nil,
    supportsDelivery:
      (@MainActor (PaneContentID, SSHProcessGeneration, SSHCredentialPurpose) -> Bool)? = nil,
    awaitPostRetrievalReadiness: @escaping @MainActor () async -> Bool = { true }
  ) -> SSHSecretInsertionRuntimeComposition {
    return SSHSecretInsertionRuntimeComposition(
      dependencies: .init(
        resolveWindow: {
          guard self.hasWindow else { return nil }
          return SSHSecretInsertionWindowState(
            windowIdentity: self.activeWindowIdentity,
            isEligible: self.windowEligible,
            workspaceID: self.workspaceID,
            tabID: self.tabID,
            keyboardOwnerPaneID: self.keyboardOwnerPaneID)
        },
        resolvePane: { paneID, tabID, workspaceID in
          guard paneID == self.paneContentID,
            tabID == self.tabID,
            workspaceID == self.workspaceID
          else { return nil }
          return self.paneIdentity
        },
        readProfile: { id in id == self.profileID ? self.profileState : .missing },
        readCredentialLinks: { id in
          guard id == self.profileID else { return [] }
          guard !self.linkReadFails else { throw SSHSecretInsertionFixtureError.invalidMetadata }
          return self.links
        },
        verifyCredentialLink: verifyCredentialLink ?? { target in
          self.profileState == .valid && !self.linkReadFails && self.links.contains {
            $0.purpose == target.purpose && $0.credentialID == target.credentialID
          }
        },
        processSnapshot: processSnapshot ?? { id, _ in
          id == self.paneContentID ? self.processState : nil
        },
        isFocusRealized: { paneID, windowIdentity in
          self.focusRealized
            && paneID == self.paneContentID
            && windowIdentity === self.terminalHostWindowIdentity
        },
        supportsDelivery: supportsDelivery ?? { paneID, generation, _ in
          paneID == self.paneContentID
            && generation == self.processState?.generation
            && self.deliverySupported
        },
        retrieve: { id in
          self.retrievedCredentialIDs.append(id)
          return .success(self.secret)
        },
        scheduler: scheduler
          ?? SSHSecretRetrievalScheduler(run: { operation in
            let result = operation()
            await MainActor.run { self.postRetrievalMutation?() }
            return result
          }),
        prepareDelivery: prepareDelivery ?? { paneID, generation, _ in
          SSHSecretInsertionPreparedDelivery(
            deliver: { bytes in
              self.deliveries.append(
                Delivery(paneContentID: paneID, generation: generation, bytes: bytes))
              return self.deliveryResult
            }, cancel: {})
        },
        awaitPostRetrievalReadiness: awaitPostRetrievalReadiness))
  }
}

private enum SSHSecretInsertionFixtureError: Error {
  case invalidMetadata
}

private final class SSHSecretInsertionWeakBox<Value: AnyObject> {
  weak var value: Value?

  init(_ value: Value) {
    self.value = value
  }
}

private final class SSHSecretInsertionLockedValues<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [Value] = []

  var values: [Value] { lock.withLock { storage } }

  func append(_ value: Value) {
    lock.withLock { storage.append(value) }
  }
}

private actor SSHSecretInsertionAsyncGate {
  private var entered = false
  private var entryWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    entered = true
    for waiter in entryWaiters {
      waiter.resume()
    }
    entryWaiters.removeAll()
    await withCheckedContinuation { releaseWaiters.append($0) }
  }

  func waitUntilEntered() async {
    guard !entered else { return }
    await withCheckedContinuation { entryWaiters.append($0) }
  }

  func open() {
    for waiter in releaseWaiters {
      waiter.resume()
    }
    releaseWaiters.removeAll()
  }
}
