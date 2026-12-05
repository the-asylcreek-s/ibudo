import Foundation
import IbudoCore
import Testing

@Suite("FilePreviewSymlinkTarget")
struct FilePreviewSymlinkTargetSwiftPMTests {
  @Test func targetOutsideTheRootIsRootedAtItsOwnFolder() {
    let escape = FilePreviewSymlinkTarget.escaping(
      resolvedPath: "/nix/store/abc-home-files/.zshrc", resolvedRoot: "/Users/me")
    #expect(escape?.path == "/nix/store/abc-home-files/.zshrc")
    #expect(escape?.root == "/nix/store/abc-home-files")
  }

  @Test(arguments: [
    ("/Users/me/a.txt", "/Users/me"), ("/Users/me", "/Users/me"), ("/a.txt", "/"),
  ])
  func targetsInsideTheRootAreNotFollowed(path: String, root: String) {
    #expect(FilePreviewSymlinkTarget.escaping(resolvedPath: path, resolvedRoot: root) == nil)
  }

  @Test func siblingFolderSharingTheRootPrefixIsOutside() {
    let escape = FilePreviewSymlinkTarget.escaping(
      resolvedPath: "/Users/me-other/a.txt", resolvedRoot: "/Users/me")
    #expect(escape?.root == "/Users/me-other")
  }

  @Test func resolvesRealLinks() throws {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibd413-" + UUID().uuidString)
    let root = base.appendingPathComponent("root")
    let outside = base.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try "x".write(to: outside.appendingPathComponent("real.txt"), atomically: true, encoding: .utf8)
    try "y".write(to: root.appendingPathComponent("own.txt"), atomically: true, encoding: .utf8)
    let escaping = root.appendingPathComponent("escaping").path
    try FileManager.default.createSymbolicLink(
      atPath: escaping, withDestinationPath: outside.appendingPathComponent("real.txt").path)
    try FileManager.default.createSymbolicLink(
      atPath: root.appendingPathComponent("inside").path, withDestinationPath: "own.txt")

    let followed = FilePreviewSymlinkTarget.escaping(path: escaping, root: root.path)
    let realOutside = Self.realPath(outside)
    #expect(followed?.path == realOutside + "/real.txt")
    #expect(followed?.root == realOutside)
    #expect(FilePreviewSymlinkTarget.escaping(path: root.appendingPathComponent("inside").path, root: root.path) == nil)
    #expect(FilePreviewSymlinkTarget.escaping(path: root.appendingPathComponent("missing").path, root: root.path) == nil)
  }

  /// `resolvingSymlinksInPath` drops `/private`, which `realpath` keeps.
  private static func realPath(_ url: URL) -> String {
    let resolved = realpath(url.path, nil)!
    defer { free(resolved) }
    return String(cString: resolved)
  }
}
