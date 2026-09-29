import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite struct GitRemoteSyncUncertaintySwiftPMTests {
  @Test(arguments: [false, true], [false, true])
  func pushAndPublishRetainStartEvidenceWhenCompletionIsLost(publish: Bool, didStart: Bool) async throws {
    for observation in ["unreadable", "unchanged", "applied"] {
      let fixture = try RemoteSyncServiceFixture(hasUpstream: !publish)
      let destination = publish ? "refs/heads/topic" : "refs/heads/review"
      let before = publish ? Data() : Data("1111111111111111111111111111111111111111\t\(destination)\n".utf8)
      let after: GitCommandResult
      switch observation {
      case "applied":
        after = .succeeded(stdout: Data("\(fixture.localOID.rawValue)\t\(destination)\n".utf8), stderr: Data())
      case "unchanged":
        after = .succeeded(stdout: before, stderr: Data())
      default:
        after = GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "remote git", didStart: false)
      }
      await fixture.runner.setResults([
        .succeeded(stdout: before, stderr: Data()),
        GitCommandResult(
          stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "remote git",
          didStart: didStart, outcomeUncertain: true),
        after,
      ])
      if publish {
        await fixture.authorities.setPostPublishUpstream(GitRemoteSyncUpstream(
          remoteName: fixture.remote, remoteFullRef: try GitFullRef(destination),
          remoteTrackingFullRef: try GitFullRef("refs/remotes/upstream/topic"),
          remoteTrackingObjectID: fixture.localOID))
      }
      let result = await fixture.service.execute(
        action: publish ? .publish(fixture.remote) : .push, capturedAuthority: fixture.authority,
        operationID: GitOperationID("uncertain-\(observation)"), requestID: GitRequestID("uncertain"))
      #expect(result.commandStartDisposition == (didStart ? .started : .possiblyDispatched))
      #expect(result.outcome == (observation == "applied" ? .succeeded : .unresolved))
      #expect(result.localRefreshEffect != nil)
      #expect(result.reconciliationEvidence == .completed)
      #expect(await fixture.runner.requests.count == 3)
      #expect(await fixture.runner.requests.filter { $0.arguments.first == "push" }.count == 1)
    }
  }
}
