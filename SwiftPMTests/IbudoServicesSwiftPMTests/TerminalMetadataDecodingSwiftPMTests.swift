import Foundation
import Testing

@testable import IbudoServices

struct TerminalMetadataDecodingSwiftPMTests {
  private func decode(_ json: String) throws -> ServerSessionService.TerminalMetadata {
    try JSONDecoder().decode(ServerSessionService.TerminalMetadata.self, from: Data(json.utf8))
  }

  @Test func readsTheCommandsFinishedCounter() throws {
    let metadata = try decode(#"{"cwd":"/repo","title":"zsh","commandsFinished":12}"#)
    #expect(metadata.commandsFinished == 12)
    #expect(metadata.cwd == "/repo")
  }

  @Test func olderServersOmitTheCounter() throws {
    #expect(try decode(#"{"cwd":"/repo"}"#).commandsFinished == nil)
  }

  @Test func aCounterOfTheWrongTypeDoesNotDropTheRestOfTheMetadata() throws {
    let metadata = try decode(#"{"cwd":"/repo","commandsFinished":"many"}"#)
    #expect(metadata.commandsFinished == nil)
    #expect(metadata.cwd == "/repo")
  }
}
