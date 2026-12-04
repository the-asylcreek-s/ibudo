import Foundation
import IbudoCore
import Testing

@Suite("RemoteFilePreviewContractSwiftPMTests")
struct RemoteFilePreviewContractSwiftPMTests {
  @Test(arguments: [
    "revision", "profile", "host", "user", "port", "auth", "identity", "options", "outside",
  ])
  func reconnectRequiresSameProfileAndFullConnectionSnapshot(change: String) throws {
    let id = UUID()
    let originalProfile = try SSHProfile(
      id: id, displayName: "Connection", address: "example.test", username: "user", port: 22,
      createdAt: .distantPast, updatedAt: .distantPast)
    let location = try RemoteFileLocation(
      sourcePaneContentID: "old", launchIdentity: .init(profile: originalProfile),
      rootPath: "/home/project", path: "/home/project/file.txt", sourceName: "Connection")
    let profile = try SSHProfile(
      id: change == "profile" ? UUID() : id, profileRevision: 2, displayName: "Renamed",
      address: change == "host" ? "other.test" : "example.test",
      username: change == "user" ? "other" : "user",
      port: change == "port" ? 2222 : 22,
      authenticationMode: change == "auth" ? .interactive : .agentOrDefault,
      identityFileReferences: change == "identity" ? [try .init(path: "/keys/id")] : [],
      supportedOptions: change == "options" ? .init(identitiesOnly: .yes) : .empty,
      createdAt: .distantPast, updatedAt: Date())
    let result = location.reconnecting(
      sourcePaneContentID: "new", launchIdentity: try .init(profile: profile),
      rootPath: change == "outside" ? "/elsewhere" : "/home")
    #expect((result != nil) == (change == "revision"))
    if let result {
      #expect(result.path == location.path)
      #expect(result.rootPath == "/home")
      #expect(result.sourceName == "Connection")
    }
  }

  @Test func manualReconnectRequiresExactCapturedIntent() throws {
    let original = try remote()
    #expect(
      original.reconnecting(
        sourcePaneContentID: "new", launchIdentity: original.launchIdentity,
        rootPath: "/") != nil)
    #expect(
      original.reconnecting(
        sourcePaneContentID: "new",
        launchIdentity: .testProfile(address: "other@book"), rootPath: "/") == nil)
  }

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
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"), rootPath: "/project",
      path: path)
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

  @Test func remoteSameFileIgnoresTheRootItWasOpenedUnder() throws {
    let identity = SSHPaneLaunchIdentity.testProfile(address: "book")
    func location(root: String, source: PaneContentID = "ssh-1", path: String = "/home/u/proj/src/a.txt")
      throws -> FilePreviewLocation
    {
      .remote(
        try RemoteFileLocation(
          sourcePaneContentID: source, launchIdentity: identity, rootPath: root, path: path))
    }
    let fromProject = try location(root: "/home/u/proj")
    #expect(fromProject.matchesSameFile(try location(root: "/home/u/proj/src")))
    #expect(!fromProject.matchesSameFile(try location(root: "/home/u/proj", source: "ssh-2")))
    #expect(!fromProject.matchesSameFile(try location(root: "/home/u/proj", path: "/home/u/proj/src/b.txt")))
    #expect(
      !fromProject.matchesSameFile(
        .remote(
          try RemoteFileLocation(
            sourcePaneContentID: "ssh-1", launchIdentity: .testProfile(address: "other"),
            rootPath: "/home/u/proj", path: "/home/u/proj/src/a.txt"))))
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
