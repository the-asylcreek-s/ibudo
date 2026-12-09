import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

/// Decodes the frames the Go server really writes. `TestSessionStreamExportFixtures` in
/// `TerminalServer/internal/server/host_session_stream_fixture_test.go` regenerates them.
struct ServerSessionStreamFixtureTests {
  private let identity = ServerIdentity(serverID: "owner", epoch: "epoch")

  @Test(.timeLimit(.minutes(1)))
  func snapshotFrameDecodes() throws {
    guard case .event(.snapshot(let snapshot)) = try decode("snapshot") else {
      Issue.record("expected a snapshot event")
      return
    }
    #expect(snapshot.identity == identity)
    #expect(snapshot.cause == "subscribe")
    #expect(snapshot.sequence == 1)
    #expect(snapshot.lineage.resetCounter == 0)
    #expect(snapshot.lineage.databaseGeneration.isEmpty == false)
    #expect(snapshot.rows.windows.map(\.id) == ["w"])
    #expect(snapshot.rows.windows.first?.selectedWorkspaceID == "ws")
    #expect(snapshot.rows.workspaces.map(\.id) == ["ws"])
    #expect(snapshot.rows.workspaceTabs.map(\.id) == ["t1", "t2"])
    #expect(snapshot.rows.workspaceTabs.map(\.position) == [0, 1])
    #expect(snapshot.rows.paneTabs.map(\.id) == ["p1", "p2", "p3"])
    #expect(snapshot.rows.paneTabs.first?.payload == #"{"title":"a/b"}"#)
    #expect(snapshot.rows.layoutSnapshots.map(\.workspaceTabID) == ["t1", "t2"])
    #expect(snapshot.resetTerminals.isEmpty)
    #expect(
      snapshot.terminalMetadata == ["p1": .init(cwd: "/tmp", title: "shell")])
    #expect(
      snapshot.programStatus == [
        "p1": [
          ProgramStatusRecord(
            state: .working, progress: 40, app: "make", message: "Built", updatedAt: 1000)
        ]
      ])
  }

  @Test(.timeLimit(.minutes(1)))
  func batchFrameDecodes() throws {
    guard case .event(.batch(let batch)) = try decode("batch") else {
      Issue.record("expected a batch event")
      return
    }
    #expect(batch.sequence == 2)
    #expect(batch.upserts.paneTabs.map(\.id) == ["p1"])
    #expect(batch.upserts.paneTabs.first?.payload == #"{"title":"changed"}"#)
    #expect(batch.upserts.windows.isEmpty)
    #expect(batch.deletes.map(\.table) == [.paneTabs])
    #expect(batch.deletes.map(\.id) == ["p3"])
  }

  @Test(.timeLimit(.minutes(1)))
  func metadataFrameDecodes() throws {
    guard case .event(.metadata(let metadata)) = try decode("metadata") else {
      Issue.record("expected a metadata event")
      return
    }
    #expect(
      metadata
        == ServerSessionMetadata(
          terminal: ["p1": .init(cwd: "/var", title: "vim")],
          programStatus: ["p1": [ProgramStatusRecord(state: .done, app: "make", message: "Built", updatedAt: 1000)]]))
  }

  @Test(.timeLimit(.minutes(1)))
  func subscribeAckDecodes() throws {
    guard case .service(let id) = try decode("subscribe-ack") else {
      Issue.record("expected a service frame")
      return
    }
    #expect(id == "s-1")
    let response = try JSONDecoder().decode(
      ServerSessionStream.Reply.self, from: try line("subscribe-ack")
    ).service
    #expect(response.version == 1)
    #expect(response.identity == identity)
    #expect(response.result?.mode == "snapshot")
    #expect(response.error == nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func staleIdentityReplyDecodes() throws {
    let response = try JSONDecoder().decode(
      ServerSessionStream.Reply.self, from: try line("stale-identity")
    ).service
    #expect(response.id == "s-1")
    #expect(response.identity == identity)
    #expect(response.result == nil)
    #expect(response.error?.code == "stale_identity")
    #expect(response.error?.phase == "before_execution")
  }

  private func decode(_ name: String) throws -> ServerSessionStream.Frame {
    try ServerSessionStream.decode(try line(name), identity: identity)
  }

  private func line(_ name: String) throws -> Data {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let url = root.appendingPathComponent("TerminalServer/testdata/session-stream/\(name).json")
    var data = try Data(contentsOf: url)
    if data.last == 10 { data.removeLast() }
    return data
  }
}
