import CryptoKit
import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerExchangeInlineTests {
  private struct Blob: Codable, Equatable, Sendable { let blob: String }

  private func exchange(_ server: ExchangeServer) -> ServerExchange {
    ServerExchange(
      namespace: "session", client: ServerServiceClient(transport: server),
      identity: ServerIdentity(serverID: "owner", epoch: server.epoch))
  }

  @Test
  func smallReadIsOneRoundTrip() async throws {
    let server = ExchangeServer(result: Blob(blob: "small"))
    let reply = try await exchange(server).execute(
      "read", payload: ["id": "layout"], mutation: false, returning: Blob.self)
    #expect(reply.value == Blob(blob: "small"))
    #expect(reply.cursor.revision == 7)
    #expect(await server.methods == ["begin"])
    #expect(await server.inlineBegins == 1)
  }

  @Test
  func largeResultPagesAtTheAdvertisedSize() async throws {
    let blob = Blob(blob: String(repeating: "x", count: 600 * 1_024))
    let server = ExchangeServer(result: blob)
    let reply = try await exchange(server).execute(
      "read", payload: ["id": "layout"], mutation: false, returning: Blob.self)
    #expect(reply.value == blob)
    #expect(await server.pageSizes == [262_144, 262_144, 262_144])
    // The release is not awaited, so it arrives after the result.
    await server.waitForRelease()
    #expect(await server.methods == ["begin", "page", "page", "page", "release"])
  }

  @Test
  func mutationsAndLargePayloadsAreStaged() async throws {
    let server = ExchangeServer(result: Blob(blob: "ok"))
    let staged = exchange(server)
    _ = try await staged.execute(
      "reset", payload: ["id": "layout"], mutation: true, returning: Blob.self)
    _ = try await staged.execute(
      "read", payload: ["blob": String(repeating: "z", count: 40 * 1_024)], mutation: false,
      returning: Blob.self)
    #expect(await server.inlineBegins == 0)
    let methods = await server.methods
    #expect(methods.filter { $0 == "begin" }.count == 2)
    #expect(methods.contains("append"))
    #expect(methods.contains("submit"))
  }
}

/// The owner side of an exchange.
actor ExchangeServer: ServerServiceTransport {
  nonisolated let epoch = UUID().uuidString
  private let output: Data
  private var received = 0
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
  private(set) var methods: [String] = []
  private(set) var inlineBegins = 0
  private(set) var pageSizes: [Int] = []

  init<Result: Encodable>(result: Result) {
    output = try! JSONEncoder().encode(result)
  }

  func waitForRelease() async {
    if methods.contains("release") { return }
    await withCheckedContinuation { releaseWaiters.append($0) }
  }

  private func receipt(state: String, inline: Bool = false) -> [String: Any] {
    var receipt: [String: Any] = [
      "id": "11111111-2222-3333-4444-555555555555", "state": state, "received": received,
      "size": state == "completed" ? output.count : 0, "revision": 7, "pageLimit": 262_144,
    ]
    if inline, output.count <= 64 * 1_024 { receipt["result"] = output.base64EncodedString() }
    return receipt
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    let payload = service["payload"] as? [String: Any] ?? [:]
    let operation = method.replacingOccurrences(of: "session.exchange.", with: "")
    var reply: [String: Any] = [
      "version": 1, "id": try #require(service["id"] as? String), "revision": 7,
      "identity": ["serverID": "owner", "epoch": epoch],
    ]
    if method == "server.info" {
      reply["result"] = ["hostname": "host", "home": "/home", "os": "darwin", "methods": []]
    } else {
      methods.append(operation)
      switch operation {
      case "begin":
        if let encoded = payload["data"] as? String {
          inlineBegins += 1
          received = try #require(Data(base64Encoded: encoded)).count
          reply["result"] = receipt(state: "completed", inline: true)
        } else {
          received = 0
          reply["result"] = receipt(state: "staging")
        }
      case "append":
        let encoded = try #require(payload["data"] as? String)
        received += try #require(Data(base64Encoded: encoded)).count
        reply["result"] = receipt(state: "staging")
      case "submit", "status":
        reply["result"] = receipt(state: "completed")
      case "page":
        let offset = try #require(payload["offset"] as? Int)
        let requested = try #require(payload["pageSize"] as? Int)
        pageSizes.append(requested)
        let count = min(requested, 256 * 1_024, output.count - offset)
        reply["result"] = [
          "id": "11111111-2222-3333-4444-555555555555", "offset": offset, "size": output.count,
          "data": output.subdata(in: offset..<(offset + count)).base64EncodedString(),
        ]
      case "release":
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
        reply["result"] = receipt(state: "completed")
      default:
        throw ServerServiceError.unsupported
      }
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
