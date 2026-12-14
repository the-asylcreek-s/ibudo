import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSessionServiceTests {
  @Test
  func readRequiresACompletePage() async throws {
    let result = Data("""
      {"sessionRevision":"current","sequence":9,"resetTerminals":["local"],
      "lineage":{"databaseGeneration":"gen","resetCounter":0},"snapshot":{
      "windows":[],"workspaces":[],"workspaceTabs":[],"paneTabs":[],"layoutSnapshots":[]}}
      """.utf8)
    for shortPage in [false, true] {
      let transport = ExchangeTransport(
        namespace: "session", result: result, shortPage: shortPage)
      let service = session(using: transport)
      do {
        let loaded = try await service.read()
        #expect(!shortPage)
        #expect(loaded.value.sessionRevision == "current")
        #expect(loaded.value.sequence == 9)
        #expect(loaded.value.resetTerminals == ["local"])
        #expect(loaded.cursor.revision == 7)
      } catch ServerServiceError.invalidResponse {
        #expect(shortPage)
      }
      await transport.waitForRelease()
      #expect(await transport.releaseCount == 1)
    }
  }

  @Test
  func lostSubmitAndPageRepliesRecoverTheSameMutation() async throws {
    let transport = ExchangeTransport(
      loseSubmitReply: true, namespace: "session",
      result: Data(#"{"sessionRevision":"next","removedTabs":[]}"#.utf8), loseFirstPage: true)
    let reply = try await session(using: transport).reset(
      expectedRevision: "current", resetTerminals: [])
    #expect(reply.sessionRevision == "next")
    #expect(await transport.submitCount == 1)
    #expect(await transport.statusCount == 2)
    await transport.waitForRelease()
    #expect(await transport.releaseCount == 1)
  }

  @Test
  func epochChangeThwartsThePinnedLayoutWrite() async throws {
    let transport = ExchangeTransport(changeEpochOnAppend: true, namespace: "session")
    do {
      _ = try await session(using: transport).reset(expectedRevision: "current", resetTerminals: [])
      Issue.record("Expected stale identity")
    } catch ServerServiceError.staleIdentity {}
    #expect(await transport.submitCount == 0)
  }

  private func session(using transport: ExchangeTransport) -> ServerSessionService {
    ServerSessionService(
      client: ServerServiceClient(transport: transport),
      identity: ServerIdentity(serverID: "owner", epoch: "epoch"))
  }
}
