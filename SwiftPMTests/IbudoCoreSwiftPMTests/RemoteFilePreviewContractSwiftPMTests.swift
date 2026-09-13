import Foundation
import IbudoCore
import Testing

@Suite("RemoteFilePreviewContractSwiftPMTests")
struct RemoteFilePreviewContractSwiftPMTests {
  @Test func sourceNameSurvivesRestoreWithoutChangingRemoteIdentity() throws {
    let original = try remote()
    var named = original
    named.sourceName = "lasyl-book"
    let restored = try JSONDecoder().decode(
      RemoteFileLocation.self, from: JSONEncoder().encode(named))
    #expect(restored.sourceLabel == "lasyl-book")
    #expect(restored == original)
    #expect(Set([original, restored]).count == 1)
    #expect(
      try JSONDecoder().decode(
        RemoteFileLocation.self,
        from: JSONEncoder().encode(original)
      ).sourceLabel == "book")
  }

  private func remote(_ path: String = "/project/file.txt", source: PaneContentID = "ssh-1") throws
    -> RemoteFileLocation
  {
    try RemoteFileLocation(
      sourcePaneContentID: source,
      launchIdentity: .manual(SSHHostIntent(rawHost: "book")), rootPath: "/project", path: path)
  }

  @Test func legacyLocalEncodingRemainsCompatible() throws {
    let local = try LocalFileLocation(path: "/project/file.txt", rootPath: "/project")
    let oldData = try JSONEncoder().encode(local)
    let decoded = try JSONDecoder().decode(FilePreviewLocation.self, from: oldData)
    #expect(decoded == .local(local))
    let encoded = try JSONEncoder().encode(decoded)
    #expect(try JSONDecoder().decode(LocalFileLocation.self, from: encoded) == local)
  }

  @Test func remoteRoundTripRetainsOnlyDurableLocation() throws {
    let location = FilePreviewLocation.remote(try remote())
    let context = FilePreviewPaneContext(location: location)
    let data = try JSONEncoder().encode(context)
    #expect(try JSONDecoder().decode(FilePreviewPaneContext.self, from: data) == context)
    let json = String(decoding: data, as: UTF8.self)
    for ephemeralField in ["toolInstanceID", "registrationGeneration", "remoteCapabilitySessionID"]
    {
      #expect(!json.contains(ephemeralField))
    }
    #expect(location.local == nil)
    #expect(!location.matchesSameLocalFile(try LocalFileLocation(path: location.path)))
  }

  @Test func remoteProvenanceRejectsDifferentSourceAndByteDistinctPaths() throws {
    let location = FilePreviewLocation.remote(try remote())
    #expect(!location.matchesSameFile(.remote(try remote(source: "ssh-2"))))
    let composed = try remote("/project/caf\u{e9}.txt")
    let decomposed = try remote("/project/cafe\u{301}.txt")
    #expect(composed != decomposed)
    let first = FilePreviewRequestIdentity(
      workspaceID: "w", tabID: "t", paneID: "p",
      location: location, generation: .initial)
    #expect(!first.accepts(resultFor: first.withLocation(.remote(try remote(source: "ssh-2")))))
  }

  @Test func remotePathsAreValidatedOnConstructionAndDecode() throws {
    #expect(throws: SSHRemoteFilesError.self) { try remote("/project/../secret") }
    #expect(throws: SSHRemoteFilesError.self) { try remote("/outside/file") }
    let data = try JSONEncoder().encode(remote())
    let invalid = String(decoding: data, as: UTF8.self)
      .replacingOccurrences(of: "file.txt", with: "../secret")
    #expect(throws: Error.self) {
      try JSONDecoder().decode(RemoteFileLocation.self, from: Data(invalid.utf8))
    }
  }

  @Test func remotePreviewCannotBecomeLocalWatchScope() throws {
    #expect(throws: LocalFileWatchValidationError.self) {
      try LocalFilePreviewWatchScope(
        workspaceID: "w", workspaceTabID: "t", paneID: "p",
        context: FilePreviewPaneContext(location: .remote(try remote())),
        recoveryRootPath: "/project")
    }
  }
}
