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
}
