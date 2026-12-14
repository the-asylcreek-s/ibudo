import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerDirectReadTests {
  enum Read: CaseIterable {
    case sshList, sshRead, snippetList, snippetRead

    var directMethod: String {
      switch self {
      case .sshList: "ssh.profiles.list"
      case .sshRead: "ssh.profiles.read"
      case .snippetList: "snippets.list"
      case .snippetRead: "snippets.read"
      }
    }

    /// A comparable rendering of the decoded value.
    func run(_ client: ServerServiceClient) async throws -> String {
      switch self {
      case .sshList:
        return "\(try await ServerSSHService(client: client).profiles().value)"
      case .sshRead:
        let profile = try await ServerSSHService(client: client).profile(id: UUID())
        return "\(String(describing: profile))"
      case .snippetList:
        let snippets = try await ServerSnippetsService(client: client).listSnippets().value
        return snippets.map { "\($0.id.rawValue)|\($0.title)|\($0.body)" }.joined(separator: ",")
      case .snippetRead:
        let snippet = try await ServerSnippetsService(client: client).snippet(id: "id").value
        return snippet.map { "\($0.id.rawValue)|\($0.title)|\($0.body)" } ?? "nil"
      }
    }

    func warm(_ client: ServerServiceClient) async throws {
      switch self {
      case .sshList, .sshRead: _ = try await ServerSSHService(client: client).identity()
      case .snippetList, .snippetRead:
        _ = try await ServerSnippetsService(client: client).identity()
      }
    }
  }

  @Test(arguments: Read.allCases)
  func smallReadCostsOneRequestAndNoExchange(_ read: Read) async throws {
    let transport = DirectReadTransport()
    let client = ServerServiceClient(transport: transport)
    try await read.warm(client)
    await transport.clearMethods()
    _ = try await read.run(client)
    #expect(await transport.methods == [read.directMethod])
  }

  @Test(arguments: Read.allCases)
  func tooLargeFallsBackToTheExchangeWithTheSameValue(_ read: Read) async throws {
    let direct = try await read.run(ServerServiceClient(transport: DirectReadTransport()))
    let transport = DirectReadTransport(direct: .remote("too_large"))
    let fallback = try await read.run(ServerServiceClient(transport: transport))
    #expect(fallback == direct)
    let methods = await transport.methods
    #expect(methods.contains(read.directMethod))
    #expect(methods.contains { $0.contains(".exchange.submit") })
  }

  @Test(arguments: Read.allCases)
  func otherRemoteErrorsDoNotFallBack(_ read: Read) async throws {
    let transport = DirectReadTransport(direct: .remote("storage_busy"))
    do {
      _ = try await read.run(ServerServiceClient(transport: transport))
      Issue.record("Expected the remote error")
    } catch ServerServiceError.remote(let code, _) {
      #expect(code == "storage_busy")
    }
    #expect(await transport.methods.allSatisfy { !$0.contains(".exchange.") })
  }

  @Test
  func snippetsReuseTheHandshakeAcrossCalls() async throws {
    let transport = DirectReadTransport()
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    _ = try await service.listSnippets()
    _ = try await service.snippet(id: "id")
    _ = try await service.listSnippets()
    #expect(await transport.methods.filter { $0 == "server.info" }.count == 1)
  }

  @Test
  func snippetsRecoverOnceFromAStaleCachedEpoch() async throws {
    let transport = DirectReadTransport()
    let service = ServerSnippetsService(client: ServerServiceClient(transport: transport))
    _ = try await service.identity()
    await transport.restart()
    await transport.clearMethods()
    let listed = try await service.listSnippets()
    #expect(listed.value.count == 1)
    #expect(await transport.methods == ["snippets.list", "server.info", "snippets.list"])
  }
}

/// Answers direct reads, and the exchange when a direct read is configured to fail.
private actor DirectReadTransport: ServerServiceTransport {
  enum Direct {
    case ok
    case remote(String)
  }

  private let direct: Direct
  private var epoch = "epoch"
  private let operationID = UUID().uuidString
  private var method = ""
  private var input = Data()
  private var output = Data()
  private(set) var methods: [String] = []

  init(direct: Direct = .ok) { self.direct = direct }

  func clearMethods() { methods.removeAll() }
  func restart() { epoch = "restarted-epoch" }

  private static var profile: [String: Any] {
    ["invalid": ["_0": ["reasonCodes": ["invalid_revision"]]]]
  }
  private static var snippet: [String: Any] {
    [
      "id": "id", "title": "Title", "body": "body",
      "createdAt": "2026-11-12T00:00:00Z", "updatedAt": "2026-11-12T00:00:00Z",
    ]
  }

  private func reply(for method: String) -> (object: Any, list: [Any]?)? {
    switch method {
    case "ssh.profiles.list": (["profiles": [Self.profile]], [Self.profile])
    case "ssh.profiles.read": (["profile": Self.profile], nil)
    case "snippets.list": (["snippets": [Self.snippet]], [Self.snippet])
    case "snippets.read": (["snippet": Self.snippet, "deleted": false], nil)
    default: nil
    }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let name = try #require(service["method"] as? String)
    let id = try #require(service["id"] as? String)
    let payload = try #require(service["payload"] as? [String: Any])
    methods.append(name)
    var body: [String: Any] = [:]
    switch name {
    case "server.info":
      body["result"] = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []]
    case "ssh.exchange.begin", "snippets.exchange.begin":
      let staged = try #require(payload["method"] as? String)
      method = staged.contains(".") ? staged : "snippets.\(staged)"
      input = Data()
      output = Data()
      body["result"] = receipt(state: "staging")
    case "ssh.exchange.append", "snippets.exchange.append":
      let encoded = try #require(payload["data"] as? String)
      input.append(try #require(Data(base64Encoded: encoded)))
      body["result"] = receipt(state: "staging")
    case "ssh.exchange.submit", "snippets.exchange.submit":
      let staged = try #require(reply(for: method))
      if let list = staged.list {
        for item in list {
          output.append(try JSONSerialization.data(withJSONObject: item))
          output.append(10)
        }
      } else {
        output = try JSONSerialization.data(withJSONObject: staged.object)
      }
      body["result"] = receipt(state: "completed")
    case "ssh.exchange.status", "snippets.exchange.status", "ssh.exchange.release",
      "snippets.exchange.release":
      body["result"] = receipt(state: "completed")
    case "ssh.exchange.page", "snippets.exchange.page":
      let offset = try #require(payload["offset"] as? Int)
      body["result"] = [
        "id": operationID, "offset": offset, "size": output.count,
        "data": output.subdata(in: offset..<min(offset + 32 * 1_024, output.count))
          .base64EncodedString(),
      ]
    default:
      let staged = try #require(reply(for: name))
      switch direct {
      case .ok: body["result"] = staged.object
      case .remote(let code): body["error"] = ["code": code, "message": code]
      }
    }
    body.merge([
      "version": 1, "id": id, "identity": ["serverID": "owner", "epoch": epoch], "revision": 1,
    ]) { current, _ in current }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": body])
  }

  private func receipt(state: String) -> [String: Any] {
    [
      "id": operationID, "state": state, "received": input.count, "size": output.count,
      "revision": 1, "pageLimit": 262_144,
    ]
  }
}
