import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite("ServerGitWatchSignals")
struct ServerGitWatchSignalsTests {
  private func signals(_ json: String, after cursor: [UInt64] = [5]) throws
    -> [GitRepositoryWatchSignal]
  {
    let reply = try JSONDecoder().decode(
      ServerGitService.WatchReply.self, from: Data(json.utf8))
    return ServerGitService.signals(for: reply, after: cursor)
  }

  @Test
  func rolesBecomeOneSignalEach() throws {
    let all = try signals(
      #"{"after":[9],"changed":true,"droppedDetail":false,"roles":["config","head","index","packedRefs","refs","stash","workingTree"]}"#
    )
    #expect(
      all == [
        .configChanged, .headReplacement, .indexReplacement, .packedRefsChanged, .refsChanged,
        .stashRefChanged, .worktreeContent(.changed),
      ])
  }

  @Test
  func workingTreePathsScopeTheSignalAndAbsentPathsMeanAnything() throws {
    #expect(
      try signals(
        #"{"after":[9],"changed":true,"droppedDetail":false,"roles":["workingTree"],"paths":["src/a.go","b.go"]}"#
      ) == [.worktreeContent(.changed, paths: .paths(["src/a.go", "b.go"]))])
    #expect(
      try signals(
        #"{"after":[9],"changed":true,"droppedDetail":false,"roles":["workingTree"]}"#)
        == [.worktreeContent(.changed, paths: .all)])
    // Dropped detail refreshes everything whatever paths came with it.
    #expect(
      try signals(
        #"{"after":[9],"changed":true,"droppedDetail":true,"roles":["workingTree"],"paths":["a"]}"#)
        == [.droppedDetail])
  }

  @Test
  func anUnchangedPollYieldsNothing() throws {
    #expect(
      try signals(#"{"after":[9],"changed":false,"droppedDetail":false,"roles":[]}"#).isEmpty)
  }

  @Test
  func droppedDetailAndAnOlderServerRefreshEverything() throws {
    #expect(
      try signals(#"{"after":[9],"changed":true,"droppedDetail":true,"roles":["head"]}"#)
        == [.droppedDetail])
    // An older server sends no roles and always drops detail.
    #expect(try signals(#"{"after":[9],"changed":true,"droppedDetail":true}"#) == [.droppedDetail])
    // A change that names nothing, a lost cursor and a cursor that went backwards cannot be trusted.
    #expect(
      try signals(#"{"after":[9],"changed":true,"droppedDetail":false,"roles":[]}"#)
        == [.droppedDetail])
    #expect(
      try signals(#"{"after":null,"changed":true,"droppedDetail":false,"roles":[]}"#)
        == [.droppedDetail])
    #expect(
      try signals(#"{"after":[3],"changed":false,"droppedDetail":false,"roles":[]}"#)
        == [.droppedDetail])
  }

  @Test
  func anUnknownRoleIsAFullRefreshSignal() throws {
    #expect(
      try signals(#"{"after":[9],"changed":true,"droppedDetail":false,"roles":["tags"]}"#)
        == [.unknown])
  }
}
