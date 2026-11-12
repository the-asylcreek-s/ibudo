import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSSHImportServiceTests {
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
  private(set) var commitPayload: Data?
  var activeCount: Int { entries.count }

  init(redirect: Bool = false) throws {
    self.redirect = redirect
    let profile = try SSHProfile(
      displayName: "warned", address: "host",
      supportedOptions: SSHProfileOptions(proxyCommand: "nc %h %p"),
      createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    preview = try SSHImportPreview(outcomes: [
      .warned(SSHImportWarnedCandidate(profile: profile, reasonCodes: [.proxyCommandExecution]))
    ])
  }

  func replaceOwner() { owner = "replacement" }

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
      var entry = try #require(entries[id])
      switch method {
      case "ssh.exchange.begin": break
      case "ssh.exchange.append":
        let encoded = try #require(payload["data"] as? String)
        entry.input.append(try #require(Data(base64Encoded: encoded)))
      case "ssh.exchange.submit":
        if entry.method == "ssh.import.preview" {
          entry.output = try JSONEncoder().encode(preview)
        } else {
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
        "revision": 0,
      ]
      if method == "ssh.exchange.page" {
        let offset = try #require(payload["offset"] as? Int)
        result = [
          "id": id, "offset": offset, "size": entry.output.count,
          "data": entry.output.subdata(in: offset..<min(offset + 32 * 1_024, entry.output.count))
            .base64EncodedString(),
        ]
      }
      if method == "ssh.exchange.release" { entries.removeValue(forKey: id) }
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
