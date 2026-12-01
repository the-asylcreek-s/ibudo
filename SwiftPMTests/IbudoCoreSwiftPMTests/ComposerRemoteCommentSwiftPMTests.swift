import Foundation
@testable import IbudoCore
import Testing

@Suite("ComposerRemoteCommentSwiftPMTests")
struct ComposerRemoteCommentSwiftPMTests {
  @Test func remoteCaptureAndMixedOutputPreserveSnapshotWithoutAuthorityLeakage() throws {
    let source = try location()
    let target = target()
    let range = try ComposerSourceLineRange(startLine: 2, endLine: 3)
    let remote = try ComposerSourceComment(id: .init("remote"), location: .remote(source),
      lineRange: range, selectedText: String(repeating: "é", count: 40_000),
      commentText: " Remote note ", remoteTarget: target)
    let local = try ComposerSourceComment(id: .init("local"),
      location: LocalFileLocation(path: source.path), lineRange: range,
      selectedText: "local", commentText: "Local note")
    #expect(remote.location != local.location)
    #expect(remote.selectedText.utf8.count == 65_536)
    #expect(remote.selectedTextWasTruncated)
    let updated = try remote.updatingCommentText("Updated")
    #expect(updated.remoteTarget == target)
    #expect(updated.location == remote.location)
    #expect(updated.selectedText == remote.selectedText)
    #expect(updated.id == remote.id)
    let draft = ComposerDraft(bodyText: "Review", sourceComments: [local, remote])
    #expect(draft.renderableText == "Review\n\nComments:\n- /project/file.swift:L2-L3\n  Local note\n- /project/file.swift:L2-L3\n  Remote note")
    #expect(!draft.renderableText.contains("secret-session"))
    #expect(!draft.renderableText.contains(source.sourceLabel))
  }

  @Test func rejectsIncompleteAndCrossPaneAuthority() throws {
    let remote = try location()
    let range = try ComposerSourceLineRange(startLine: 1, endLine: 1)
    for invalid in [nil, target(pane: "other")] {
      #expect(throws: ComposerSourceCommentValidationError.invalidSource) {
        try ComposerSourceComment(id: .init("invalid"), location: .remote(remote), lineRange: range,
          selectedText: "", commentText: "Note", remoteTarget: invalid)
      }
    }
    #expect(throws: ComposerSourceCommentValidationError.invalidSource) {
      try ComposerSourceComment(id: .init("invalid"), location: .local(LocalFileLocation(path: remote.path)),
        lineRange: range, selectedText: "", commentText: "Note", remoteTarget: target())
    }
    #expect(try location(pane: "other") != remote)
    #expect(try location(host: "other") != remote)
  }

  @Test func liveSSHSourceMatchesAcrossViewersOnlyForTheSameHelperSession() throws {
    let captured = target()
    let source = try ComposerSourceComment(
      id: .init("ssh"), location: .remote(location()), lineRange: .init(startLine: 1, endLine: 1),
      selectedText: "text", commentText: "Review", remoteTarget: captured)
    let otherViewer = target()
    #expect(captured.remoteConnectionGeneration != otherViewer.remoteConnectionGeneration)
    #expect(source.matchesLiveRemoteTarget(otherViewer))
    #expect(!source.matchesLiveRemoteTarget(target(sessionID: "new-helper")))
    #expect(!source.matchesLiveRemoteTarget(target(pane: "other")))
  }

  private func location(pane: PaneContentID = "ssh", host: String = "remote-host") throws -> RemoteFileLocation {
    try RemoteFileLocation(sourcePaneContentID: pane, launchIdentity: .testProfile(address: host),
      rootPath: "/project", path: "/project/file.swift", sourceName: "Remote source")
  }

  private func target(pane: PaneContentID = "ssh", sessionID: String = "secret-session") -> TerminalContextTarget {
    TerminalContextTarget(locality: .remote, paneContentID: pane, cwdSource: .sshRemote,
      path: "/project", remoteConnectionGeneration: .init(), remoteCapabilitySessionID: sessionID,
      remoteSession: nil, remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
  }
}
