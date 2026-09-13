import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRemoteSyncParserSwiftPMTests")
struct GitRemoteSyncParserSwiftPMTests {
  private let oid = "1111111111111111111111111111111111111111"

  @Test
  func exactRemoteRefRequiresOneExactSuccessfulRecord() throws {
    let ref = try GitFullRef("refs/heads/release/custom")
    let action = GitRemoteSyncAction.push
    let present = GitRemoteSyncParser.remoteRefObservation(
      result: .succeeded(stdout: Data("\(oid)\trefs/heads/release/custom\n".utf8), stderr: Data()),
      action: action,
      expectedRef: ref)
    let absent = GitRemoteSyncParser.remoteRefObservation(
      result: .succeeded(stdout: Data(), stderr: Data()),
      action: .publish(try GitRemoteName("-evil")),
      expectedRef: ref)
    let duplicate = GitRemoteSyncParser.remoteRefObservation(
      result: .succeeded(
        stdout: Data("\(oid)\trefs/heads/release/custom\n\(oid)\trefs/heads/release/custom\n".utf8),
        stderr: Data()), action: action, expectedRef: ref)

    #expect(present == .present(action: action, objectID: try GitObjectID(oid)))
    #expect(absent == .absent(action: .publish(try GitRemoteName("-evil"))))
    #expect(duplicate == .unreadable(action: action))
  }

  @Test
  func remoteFailureOrTruncationIsUnreadable() throws {
    let action = GitRemoteSyncAction.push
    let ref = try GitFullRef("refs/heads/main")

    #expect(
      GitRemoteSyncParser.remoteRefObservation(
        result: .failed(exitCode: 2, stdout: Data(), stderr: Data("transport".utf8)),
        action: action, expectedRef: ref) == .unreadable(action: action))
    #expect(
      GitRemoteSyncParser.remoteRefObservation(
        result: .succeeded(stdout: Data("\n".utf8), stderr: Data()),
        action: action, expectedRef: ref) == .unreadable(action: action))
    #expect(
      GitRemoteSyncParser.remoteRefObservation(
        result: .succeeded(stdout: Data(" \t \n".utf8), stderr: Data()),
        action: action, expectedRef: ref) == .unreadable(action: action))
    #expect(
      GitRemoteSyncParser.remoteRefObservation(
        result: GitCommandResult(
          stdout: Data("\(oid)\trefs/heads/main\n".utf8), stderr: Data(), exitCode: 0,
          commandSummary: "git", stdoutTruncated: true),
        action: action, expectedRef: ref) == .unreadable(action: action))
  }

  @Test
  func pushPorcelainSelectsOnlyExactSourceDestination() throws {
    let source = try GitFullRef("refs/heads/main")
    let destination = try GitFullRef("refs/heads/release/custom")
    let data = Data(
      ("=\trefs/heads/other:refs/heads/other\t[up to date]\n"
        + " \trefs/heads/main:refs/heads/release/custom\tabc..def\n").utf8)

    #expect(
      GitRemoteSyncParser.pushPorcelain(
        data, source: source, destination: destination) == .updated)
    #expect(
      GitRemoteSyncParser.pushPorcelain(
        Data("=\trefs/heads/other:refs/heads/other\t[up to date]\n".utf8),
        source: source, destination: destination) == .malformed)
  }

  @Test(arguments: ["non-fast-forward", "fetch first"])
  func pushPorcelainRecognizesExactLocalRejection(reason: String) throws {
    let source = try GitFullRef("refs/heads/main")
    let destination = try GitFullRef("refs/heads/release/custom")
    let record = "!\trefs/heads/main:refs/heads/release/custom\t[rejected] (\(reason))\n"

    #expect(
      GitRemoteSyncParser.pushPorcelain(
        Data(record.utf8), source: source, destination: destination) == .nonFastForward)
    #expect(
      GitRemoteSyncParser.pushPorcelain(
        Data((record + record).utf8), source: source, destination: destination) == .malformed)
  }

  @Test(arguments: [
    "[remote rejected] (non-fast-forward)",
    "[remote rejected] (pre-receive hook declined)",
    "[rejected] (non-fast-forward) extra",
    "[rejected] (fetch first) extra",
    "[rejected] (already exists)",
    "non-fast-forward",
  ])
  func pushPorcelainDoesNotInferRejectionReason(summary: String) throws {
    let source = try GitFullRef("refs/heads/main")
    let destination = try GitFullRef("refs/heads/release/custom")
    let output =
      "!\trefs/heads/other:refs/heads/other\t[rejected] (non-fast-forward)\n"
      + "!\trefs/heads/main:refs/heads/release/custom\t\(summary)\n"

    #expect(
      GitRemoteSyncParser.pushPorcelain(
        Data(output.utf8), source: source, destination: destination) == .rejected)
  }

  @Test(arguments: [
    "!\trefs/heads/main:refs/heads/release/custom\n",
    "!garbage\trefs/heads/main:refs/heads/release/custom\trejected\n",
    "!\trefs/heads/main:refs/heads/release/custom\trejected\n!\trefs/heads/main:refs/heads/release/custom\trejected again\n",
  ])
  func pushPorcelainRejectsMalformedRequestedRecords(output: String) throws {
    let source = try GitFullRef("refs/heads/main")
    let destination = try GitFullRef("refs/heads/release/custom")

    #expect(
      GitRemoteSyncParser.pushPorcelain(
        Data(output.utf8), source: source, destination: destination) == .malformed)
  }
}
