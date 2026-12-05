import Foundation
import IbudoCore
import Testing

@Suite("FilePreviewHostPathSwiftPMTests")
struct FilePreviewHostPathSwiftPMTests {
  private func remote(root: String = "/project") throws -> FilePreviewLocation {
    .remote(
      try RemoteFileLocation(
        sourcePaneContentID: "ssh-1",
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "book"),
        rootPath: root, path: "/project/docs/readme.md", sourceName: "book"))
  }

  private func ownerLocal(root: String? = "/project") throws -> FilePreviewLocation {
    .local(try LocalFileLocation(path: "/project/docs/readme.md", rootPath: root))
  }

  @Test(arguments: [
    ("img/a.png", "/project/docs/img/a.png"),
    ("./a.png", "/project/docs/a.png"),
    ("../a.png", "/project/a.png"),
    ("../docs/./a.png", "/project/docs/a.png"),
    ("/project/x/a.png", "/project/x/a.png"),
    ("file:///project/x/a.png", "/project/x/a.png"),
    ("file://localhost/project/x/a.png", "/project/x/a.png"),
    ("my%20pic.png", "/project/docs/my pic.png"),
    ("a.png?raw=1#frag", "/project/docs/a.png"),
  ])
  func resolvesOnRemoteHost(destination: String, expected: String) throws {
    let resolved = FilePreviewHostPath.resolve(destination, relativeTo: try remote())
    let location = try #require(resolved?.remote)
    #expect(location.path == expected)
    #expect(location.rootPath == "/project")
    #expect(location.sourcePaneContentID == "ssh-1")
    #expect(location.sourceName == "book")
    #expect(resolved?.local == nil)
  }

  @Test(arguments: [
    "../../etc/passwd", "../../../x", "/etc/passwd", "file:///etc/passwd", "/project/../etc/x",
    "%2e%2e/%2e%2e/etc/x", "file://other-host/project/a.png", "//host/project/a.png",
    "mailto:a@b.c", "ftp://host/project/a.png", "C:/project/a.png", "https://example.test/a.png",
    "",
  ])
  func rejectsOutOfRootAndUnsupportedTargets(destination: String) throws {
    #expect(FilePreviewHostPath.resolve(destination, relativeTo: try remote()) == nil)
    #expect(FilePreviewHostPath.resolve(destination, relativeTo: try ownerLocal()) == nil)
  }

  @Test func ownerLocalResolvesWithinItsRoot() throws {
    let resolved = FilePreviewHostPath.resolve("../a.png", relativeTo: try ownerLocal())
    #expect(resolved?.local?.path == "/project/a.png")
    #expect(resolved?.local?.rootPath == "/project")
    #expect(resolved?.remote == nil)
  }

  @Test func ownerLocalWithoutRootAllowsAnyAbsolutePathButNotRootEscape() throws {
    let base = try ownerLocal(root: nil)
    #expect(FilePreviewHostPath.resolve("/etc/hosts", relativeTo: base)?.local?.path == "/etc/hosts")
    #expect(FilePreviewHostPath.resolve("../../../../x", relativeTo: base) == nil)
  }

  @Test func rootOfSlashAllowsAnyRemotePath() throws {
    let base = try remote(root: "/")
    #expect(FilePreviewHostPath.resolve("/etc/hosts", relativeTo: base)?.remote?.path == "/etc/hosts")
  }

  @Test func siblingKeepsTheHostAndRejectsOutOfRootPaths() throws {
    let base = try #require(try remote().remote)

    let sibling = try #require(base.sibling(at: "/project/x/a.png"))
    #expect(sibling.sourcePaneContentID == base.sourcePaneContentID)
    #expect(sibling.launchIdentity == base.launchIdentity)
    #expect(sibling.rootPath == base.rootPath)
    #expect(sibling.sourceName == "book")
    #expect(base.sibling(at: "/etc/passwd") == nil)
    #expect(base.sibling(at: "/project/../etc/passwd") == nil)
    #expect(base.sibling(at: "relative.png") == nil)
  }
}
