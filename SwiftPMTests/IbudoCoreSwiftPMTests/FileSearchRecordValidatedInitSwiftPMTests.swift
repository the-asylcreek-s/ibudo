import Foundation
import IbudoCore
import Testing

@Suite("FileSearchRecordValidatedInitSwiftPMTests")
struct FileSearchRecordValidatedInitSwiftPMTests {
  @Test(arguments: [
    "src/App.swift",
    "README.md",
    "caf\u{65}\u{301}/u\u{308}ber.txt",  // decomposed: the identity must still be precomposed
    ".config/settings.json",
    "node_modules/pkg/index.js",
    ".git/config",
  ])
  func validatedInitMatchesTheValidatingInit(relativePath: String) throws {
    let root = "/tmp/project"
    let absolute = root + "/" + relativePath
    let standard = try FileSearchRecord(
      rootPath: root, absolutePath: absolute, kind: .file, byteSize: 7,
      modificationDate: Date(timeIntervalSince1970: 1), generation: FileSearchIndexGeneration(3))
    let validated = FileSearchRecord(
      validatedRootPath: root, absolutePath: absolute, relativePath: relativePath,
      basename: String(relativePath.split(separator: "/").last ?? ""), kind: .file, byteSize: 7,
      modificationDate: Date(timeIntervalSince1970: 1),
      isHidden: FileSearchPolicy.isHiddenRelativePath(relativePath),
      isStaticNoise: FileSearchPolicy.isStaticNoiseRelativePath(relativePath),
      generation: FileSearchIndexGeneration(3))

    #expect(validated == standard)
  }

  @Test
  func identityPathIsPrecomposedForNonASCIIAndUntouchedForASCII() {
    let decomposed = "cafe\u{301}/x.txt"
    #expect(
      FileSearchPolicy.normalizedRecordIdentityPath(decomposed) == "caf\u{E9}/x.txt")
    #expect(FileSearchPolicy.normalizedRecordIdentityPath("a/b.txt") == "a/b.txt")
    #expect(FileSearchPolicy.normalizedRecordIdentityPath("") == "")
  }
}
