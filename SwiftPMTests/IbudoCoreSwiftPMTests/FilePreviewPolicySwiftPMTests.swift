import Foundation
import IbudoCore
import Testing

@Suite("FilePreviewPolicySwiftPMTests")
struct FilePreviewPolicySwiftPMTests {
  @Test
  func resolverClassifiesMissingDirectoryUnreadableAndOversizedInputs() {
    let policy = FilePreviewPolicy(readLimit: .bytes(1024))

    #expect(policy.resolve(metadata: .missing(pathExtension: "txt"), sniff: .empty) == .missing)
    #expect(policy.resolve(metadata: .directory(pathExtension: nil), sniff: .empty) == .directory)
    #expect(policy.resolve(metadata: .unreadable(pathExtension: "txt"), sniff: .empty) == .unreadable)
    #expect(
      policy.resolve(
        metadata: .file(byteCount: 2048, isReadable: true, pathExtension: "txt"),
        sniff: .text("hello")
      ) == .oversized(byteCount: 2048, limit: 1024)
    )
  }

  @Test
  func resolverClassifiesTextImageQuickLookBinaryAndUnsupportedFiles() {
    let policy = FilePreviewPolicy(readLimit: .bytes(4096))

    #expect(
      policy.resolve(
        metadata: .file(byteCount: 18, isReadable: true, pathExtension: "swift"),
        sniff: .text("import Foundation\n")
      ) == .text(.complete)
    )
    #expect(
      policy.resolve(
        metadata: .file(byteCount: 8, isReadable: true, pathExtension: "png"),
        sniff: .bytes([0x89, 0x50, 0x4E, 0x47])
      ) == .image(.png)
    )
    #expect(
      policy.resolve(
        metadata: .file(byteCount: 300, isReadable: true, pathExtension: "pdf"),
        sniff: .bytes([0x25, 0x50, 0x44, 0x46])
      ) == .quickLookCandidate
    )
    #expect(
      policy.resolve(
        metadata: .file(byteCount: 4, isReadable: true, pathExtension: "bin"),
        sniff: .bytes([0x00, 0x01, 0x02, 0x03])
      ) == .binary
    )
    #expect(
      policy.resolve(
        metadata: .file(byteCount: 16, isReadable: true, pathExtension: nil),
        sniff: .empty
      ) == .unsupported
    )
  }

  @Test(arguments: ["mov", "mp4", "m4v", "mkv"])
  func resolverClassifiesCommonVideoFilesAsQuickLookCandidates(pathExtension: String) {
    let policy = FilePreviewPolicy(readLimit: .bytes(4096))

    #expect(
      policy.resolve(
        metadata: .file(byteCount: 16, isReadable: true, pathExtension: pathExtension),
        sniff: .bytes([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])
      ) == .quickLookCandidate
    )
  }

  @Test
  func resolverMarksTextAsTruncatedWhenSniffDidNotCoverWholeReadableFile() {
    let policy = FilePreviewPolicy(readLimit: .bytes(4096))

    #expect(
      policy.resolve(
        metadata: .file(byteCount: 1024, isReadable: true, pathExtension: "log"),
        sniff: .text("partial", byteCount: 32)
      ) == .text(.truncated(availableBytes: 32, totalBytes: 1024))
    )
  }

  @Test
  func binarySniffEvidenceWinsOverTextExtension() {
    let policy = FilePreviewPolicy(readLimit: .bytes(4096))

    #expect(
      policy.resolve(
        metadata: .file(byteCount: 4, isReadable: true, pathExtension: "txt"),
        sniff: .bytes([0x00, 0x01, 0x02, 0x03])
      ) == .binary
    )
  }

  @Test
  func invalidRawBytesDoNotBecomeTextFromExtensionOnly() {
    let policy = FilePreviewPolicy(readLimit: .bytes(4096))

    #expect(
      policy.resolve(
        metadata: .file(byteCount: 2, isReadable: true, pathExtension: "swift"),
        sniff: .bytes([0xC3, 0x28])
      ) == .binary
    )
    #expect(
      policy.resolve(
        metadata: .file(byteCount: 2, isReadable: true, pathExtension: "txt"),
        sniff: .bytes([0xC3, 0x28])
      ) == .binary
    )
  }

  @Test
  func validUTF8RawBytesWithTextExtensionResolveAsText() {
    let policy = FilePreviewPolicy(readLimit: .bytes(4096))

    #expect(
      policy.resolve(
        metadata: .file(byteCount: 12, isReadable: true, pathExtension: "txt"),
        sniff: .bytes(Array("hello world\n".utf8))
      ) == .text(.complete)
    )
  }

  @Test
  func emptyMarkdownExtensionResolvesAsText() {
    let policy = FilePreviewPolicy(readLimit: .bytes(4096))

    #expect(
      policy.resolve(
        metadata: .file(byteCount: 0, isReadable: true, pathExtension: "markdown"),
        sniff: .empty
      ) == .text(.complete)
    )
  }

  @Test
  func loadStateCarriesRequestIdentityForAsyncAcceptance() throws {
    let identity = try FilePreviewRequestIdentity(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      location: LocalFileLocation(path: "/tmp/project/image.png"),
      generation: .initial
    )

    #expect(FilePreviewLoadState.loading(identity).requestIdentity == identity)
    #expect(FilePreviewLoadState.ready(.image(.png), identity).requestIdentity == identity)
  }
}
