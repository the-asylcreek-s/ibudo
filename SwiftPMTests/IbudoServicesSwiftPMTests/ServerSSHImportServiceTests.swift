import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSSHImportServiceTests {
  @Test(arguments: ["submit", "page"])
  func interruptedPreviewReleasesItsExchange(phase: String) async throws {
    let transport = try SSHImportTransport()
    await transport.interruptPreview(at: phase)
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    do {
      _ = try await Task { try await service.previewImport() }.value
      Issue.record("Expected the preview to fail")
    } catch {
      if phase == "submit" {
        #expect(error is CancellationError)
      } else {
        #expect(error as? ServerServiceError == .timeout)
      }
    }
    #expect(await transport.waitForActiveCount(0))
  }

  @Test
  func replacementReturnsWithOldPreviewCleanupStillBlocked() async throws {
    let transport = try SSHImportTransport()
    let session = ServerSSHImportSession(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    _ = try await session.load(ownerPath: "/first")
    await transport.delayPreviewRelease()
    _ = try await session.load(ownerPath: "/second")
    #expect(await transport.activeCount == 2)
    #expect(await transport.waitForActiveCount(1))
  }

  @Test
  func defaultImportUsesOnlyAcceptedEntriesFromTheRequestedSource() async throws {
    let transport = try SSHImportTransport(includeAccepted: true)
    let session = ServerSSHImportSession(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    let preview = try await session.load(ownerPath: "/isolated/ssh-config")
    #expect(preview.outcomes.count == 2)
    let profiles = preview.confirmationProfiles(selection: .defaults)
    #expect(profiles.map(\.displayName) == ["accepted"])
    #expect(try await session.confirm(profiles: profiles, selection: .defaults) == 1)
    #expect(await transport.previewPath == "/isolated/ssh-config")
    #expect(await transport.commitCount == 1)
  }

  @Test
  func nativeImportRetryReadsOriginalReceiptWithoutReconfirmation() async throws {
    let transport = try SSHImportTransport(failCommitPage: true)
    let session = ServerSSHImportSession(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    let preview = try await session.load(ownerPath: "/owner/.ssh/config")
    guard case .warned(let candidate) = try #require(preview.outcomes.first) else { return }
    let selection = try SSHImportSelection(
      warnedProfileIDs: [candidate.profile.id],
      acknowledgedExecutableRiskProfileIDs: [candidate.profile.id])
    let selected = preview.confirmationProfiles(selection: selection)
    for _ in 0..<2 {
      do {
        _ = try await session.confirm(profiles: selected, selection: selection)
        Issue.record("Expected uncertain import")
      } catch {
        guard case ServerServiceError.remote(let code, _) = error else { throw error }
        #expect(code == "ssh_operation_unconfirmed")
      }
    }
    await transport.allowCommitPage()
    #expect(try await session.confirm(profiles: selected, selection: selection) == 1)
    #expect(await transport.commitCount == 1)
    #expect(await transport.activeCount == 0)
  }

  @Test
  func failedReplacementKeepsThePendingConfirmationReceipt() async throws {
    let transport = try SSHImportTransport(failCommitPage: true, includeAccepted: true)
    let session = ServerSSHImportSession(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    let initial = try await session.load(ownerPath: nil)
    let profiles = initial.confirmationProfiles(selection: .defaults)
    do {
      _ = try await session.confirm(profiles: profiles, selection: .defaults)
      Issue.record("Expected the first apply to be unconfirmed")
    } catch ServerServiceError.remote(let code, _) {
      #expect(code == "ssh_operation_unconfirmed")
    }

    await transport.allowCommitPage()
    do {
      _ = try await session.load(ownerPath: "/bad-config") { _ in
        throw ServerServiceError.invalidResponse
      }
      Issue.record("Expected replacement preview validation to fail")
    } catch {
      #expect(error as? ServerServiceError == .invalidResponse)
    }

    #expect(try await session.confirm(profiles: profiles, selection: .defaults) == 1)
    #expect(await transport.commitCount == 1)
    #expect(await transport.waitForActiveCount(0))
  }

  @Test(arguments: [false, true])
  func importWhoseReceiptTheServerLostStopsBlockingLaterImports(retries: Bool) async throws {
    let transport = try SSHImportTransport(failCommitPage: true)
    let session = ServerSSHImportSession(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    let preview = try await session.load(ownerPath: nil)
    guard case .warned(let candidate) = try #require(preview.outcomes.first) else { return }
    let selection = try SSHImportSelection(
      warnedProfileIDs: [candidate.profile.id],
      acknowledgedExecutableRiskProfileIDs: [candidate.profile.id])
    let selected = preview.confirmationProfiles(selection: selection)
    for code in ["ssh_operation_unconfirmed"] + (retries ? ["ssh_operation_outcome_lost"] : []) {
      do {
        _ = try await session.confirm(profiles: selected, selection: selection)
        Issue.record("Expected an unresolved import")
      } catch {
        guard case ServerServiceError.remote(let actual, _) = error else { throw error }
        #expect(actual == code)
      }
      await transport.expireReceipts()
    }
    _ = try await session.load(ownerPath: nil)
    #expect(await transport.commitCount == 1)
  }

  @Test
  func nativeImportRejectsAlteredSelectionAndReleasesCancelledPreview() async throws {
    let transport = try SSHImportTransport()
    let session = ServerSSHImportSession(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)))
    let preview = try await session.load(ownerPath: nil)
    guard case .warned(let candidate) = try #require(preview.outcomes.first) else { return }
    do {
      _ = try await session.confirm(profiles: [candidate.profile], selection: .defaults)
      Issue.record("Expected missing risk acknowledgement refusal")
    } catch { #expect(error as? ServerServiceError == .invalidResponse) }
    #expect(await transport.commitCount == 0)
    await session.cancel()
    #expect(await transport.activeCount == 0)
  }
  @Test(arguments: [false, true])
  func confirmationSendsSelectionAndAcknowledgementAgainstRetainedOwnerPreview(redirect: Bool)
    async throws
  {
    let transport = try SSHImportTransport(redirect: redirect)
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    let preview = try await service.previewImport()
    #expect(await transport.activeCount == 1)
    guard case .warned(let candidate) = try #require(preview.preview.outcomes.first) else {
      Issue.record("Missing warned preview")
      return
    }
    let restored = try await service.importPreviewResult(operationID: preview.operationID)
    #expect(restored.preview == preview.preview)
    let selection = try SSHImportSelection(
      warnedProfileIDs: [candidate.profile.id],
      acknowledgedExecutableRiskProfileIDs: [candidate.profile.id])
    let profiles = try await service.confirmImport(preview, selection: selection)
    #expect(profiles.count == 1)
    #expect(profiles[0].id != candidate.profile.id)
    #expect(await transport.activeCount == 0)
    let payload = try #require(await transport.commitPayload)
    let object = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
    #expect(Set(object.keys) == ["previewID", "selection"])
    #expect(object["previewID"] as? String == preview.operationID)
    let selected = try #require(object["selection"] as? [String: Any])
    #expect(selected["warnedProfileIDs"] as? [String] == [candidate.profile.id.uuidString])
    #expect(
      selected["acknowledgedExecutableRiskProfileIDs"] as? [String] == [
        candidate.profile.id.uuidString
      ])
  }

  @Test
  func changedOwnerCannotConfirmAnotherServersPreview() async throws {
    let transport = try SSHImportTransport()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    let preview = try await service.previewImport(ownerPath: "/owner/.ssh/config")
    await transport.replaceOwner()
    do {
      _ = try await service.confirmImport(preview, selection: .defaults)
      Issue.record("Expected owner identity refusal")
    } catch { #expect(error as? ServerServiceError == .staleIdentity) }
    #expect(await transport.commitPayload == nil)
  }
}

private actor SSHImportTransport: ServerServiceTransport {
  private struct Entry {
    let method: String
    var input = Data()
    var output = Data()
    var state = "staging"
  }
  private let preview: SSHImportPreview
  private let redirect: Bool
  private var entries: [String: Entry] = [:]
  private var owner = "owner"
  private var failCommitPage: Bool
  private var previewInterruption: String?
  private var previewReleaseDelay = false
  private(set) var commitCount = 0
  private(set) var commitPayload: Data?
  private(set) var previewPath: String?
  var activeCount: Int { entries.count }

  init(redirect: Bool = false, failCommitPage: Bool = false, includeAccepted: Bool = false) throws {
    self.redirect = redirect
    self.failCommitPage = failCommitPage
    let profile = try SSHProfile(
      displayName: "warned", address: "host",
      supportedOptions: SSHProfileOptions(proxyCommand: "nc %h %p"),
      createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    var outcomes: [SSHImportOutcome] = [
      .warned(try SSHImportWarnedCandidate(profile: profile, reasonCodes: [.proxyCommandExecution]))
    ]
    if includeAccepted {
      let accepted = try SSHProfile(
        displayName: "accepted", address: "host",
        createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
      outcomes.append(.accepted(try SSHImportAcceptedCandidate(profile: accepted)))
    }
    preview = try SSHImportPreview(outcomes: outcomes)
  }

  func interruptPreview(at phase: String) { previewInterruption = phase }
  func delayPreviewRelease() { previewReleaseDelay = true }

  func waitForActiveCount(_ expected: Int) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while entries.count != expected, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return entries.count == expected
  }

  func replaceOwner() { owner = "replacement" }
  func allowCommitPage() { failCommitPage = false }
  func expireReceipts() { entries.removeAll() }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    let requestID = try #require(service["id"] as? String)
    let payload = try #require(service["payload"] as? [String: Any])
    let id = payload["id"] as? String ?? UUID().uuidString
    var result: [String: Any]
    if method == "server.info" {
      result = ["hostname": owner, "home": "/owner", "os": "darwin", "methods": []]
    } else {
      if method == "ssh.exchange.begin" {
        entries[id] = Entry(method: try #require(payload["method"] as? String))
      }
      guard var entry = entries[id] else {
        return try JSONSerialization.data(withJSONObject: [
          "type": "service",
          "service": [
            "version": 1, "id": requestID, "identity": ["serverID": owner, "epoch": "epoch"],
            "revision": 1, "error": ["code": "missing_operation", "message": "Missing"],
          ],
        ])
      }
      switch method {
      case "ssh.exchange.begin": break
      case "ssh.exchange.append":
        let encoded = try #require(payload["data"] as? String)
        entry.input.append(try #require(Data(base64Encoded: encoded)))
      case "ssh.exchange.submit":
        if entry.method == "ssh.import.preview" {
          let fields = try #require(JSONSerialization.jsonObject(with: entry.input) as? [String: Any])
          previewPath = fields["path"] as? String
          entry.output = try JSONEncoder().encode(preview)
        } else {
          commitCount += 1
          commitPayload = entry.input
          let profile = try SSHProfile(
            displayName: "committed", address: "host", createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1))
          struct Reply: Encodable {
            let profiles: [SSHProfile]
            var confirmationOperationID: String?
          }
          entry.output = try JSONEncoder().encode(Reply(profiles: [profile]))
          if redirect {
            let originalID = UUID().uuidString
            entries[originalID] = Entry(
              method: "ssh.import.commit", input: entry.input, output: entry.output,
              state: "completed")
            entry.output = try JSONEncoder().encode(
              Reply(profiles: [], confirmationOperationID: originalID))
          }
        }
        entry.state = "completed"
      case "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release": break
      default: throw ServerServiceError.unsupported
      }
      entries[id] = entry
      result = [
        "id": id, "state": entry.state, "received": entry.input.count, "size": entry.output.count,
        "revision": 0, "pageLimit": 262_144,
      ]
      if entry.method == "ssh.import.preview", method == "ssh.exchange.\(previewInterruption ?? "")" {
        previewInterruption = nil
        if method == "ssh.exchange.submit" {
          withUnsafeCurrentTask { $0?.cancel() }
          throw CancellationError()
        }
        throw ServerServiceError.timeout
      }
      if method == "ssh.exchange.page" {
        if failCommitPage && entry.method == "ssh.import.commit" {
          throw ServerServiceError.disconnected
        }
        let offset = try #require(payload["offset"] as? Int)
        result = [
          "id": id, "offset": offset, "size": entry.output.count,
          "data": entry.output.subdata(in: offset..<min(offset + 32 * 1_024, entry.output.count))
            .base64EncodedString(),
        ]
      }
      if method == "ssh.exchange.release" {
        if entry.method == "ssh.import.preview", previewReleaseDelay {
          try await Task.sleep(for: .seconds(1))
        }
        entries.removeValue(forKey: id)
      }
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": requestID, "identity": ["serverID": owner, "epoch": "epoch"],
        "revision": 1, "result": result,
      ],
    ])
  }
}
