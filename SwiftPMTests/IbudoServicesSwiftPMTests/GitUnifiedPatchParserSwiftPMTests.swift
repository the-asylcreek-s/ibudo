import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitUnifiedPatchParserSwiftPMTests")
struct GitUnifiedPatchParserSwiftPMTests {
  @Test
  func parsesTextMetadataAndNoNewlineMarkers() throws {
    let patch = """
      diff --git a/Sources/old.swift b/Sources/new.swift
      similarity index 88%
      rename from Sources/old.swift
      rename to Sources/new.swift
      index 1111111..2222222 100644
      --- a/Sources/old.swift
      +++ b/Sources/new.swift
      @@ -1,2 +1,2 @@ declaration
       context
      -old
      +new
      \\ No newline at end of file
      """

    let result = GitUnifiedPatchParser().parse(
      Data(patch.utf8), lane: .staged, generation: 7, renderPolicy: Self.policy)

    let file = try #require(result.files.first)
    #expect(result.classification == .complete)
    #expect(file.fileID == "staged:7:0")
    #expect(file.displayPath == "Sources/new.swift")
    #expect(file.oldDisplayPath == "Sources/old.swift")
    #expect(file.status == .renamed)
    #expect(file.lane == .staged)
    #expect(file.stats == DiffStats(additions: 1, deletions: 1))
    #expect(file.hunks?.first?.header == "@@ -1,2 +1,2 @@ declaration")
    #expect(file.hunks?.first?.lines.map(\.kind) == [.context, .deletion, .addition, .noNewline])
  }

  @Test
  func keepsDuplicateLookingHunksAndLaneIDsDistinct() throws {
    let patch = """
      diff --git a/file.txt b/file.txt
      --- a/file.txt
      +++ b/file.txt
      @@ -1 +1 @@
      -old
      +new
      @@ -1 +1 @@
      -old
      +new
      """
    let parser = GitUnifiedPatchParser()

    let unstaged = parser.parse(
      Data(patch.utf8), lane: .unstaged, generation: 2, renderPolicy: Self.policy)
    let staged = parser.parse(
      Data(patch.utf8), lane: .staged, generation: 2, renderPolicy: Self.policy)

    let unstagedFile = try #require(unstaged.files.first)
    let stagedFile = try #require(staged.files.first)
    #expect(unstagedFile.fileID != stagedFile.fileID)
    #expect(unstagedFile.hunks?.count == 2)
    #expect(Set(unstagedFile.hunks?.map(\.hunkID) ?? []).count == 2)
  }

  @Test
  func classifiesBinaryModeOnlySubmoduleMalformedAndTruncatedInput() throws {
    let patch = """
      diff --git a/image.png b/image.png
      index 1111111..2222222 100644
      Binary files a/image.png and b/image.png differ
      diff --git a/script.sh b/script.sh
      old mode 100644
      new mode 100755
      diff --git a/vendor/lib b/vendor/lib
      index 1111111..2222222 160000
      --- a/vendor/lib
      +++ b/vendor/lib
      @@ -1 +1 @@
      -Subproject commit 1111111
      +Subproject commit 2222222
      diff --git a/broken.txt b/broken.txt
      --- a/broken.txt
      +++ b/broken.txt
      @@ not-a-range @@
      +broken
      """
    let parser = GitUnifiedPatchParser()

    let result = parser.parse(
      Data(patch.utf8), lane: .unstaged, generation: 1, renderPolicy: Self.policy)
    let truncated = parser.parse(
      Data(patch.utf8), lane: .unstaged, generation: 1, isTruncated: true,
      renderPolicy: Self.policy)

    #expect(result.files[0].isBinary)
    #expect(result.files[0].fallback != nil)
    #expect(result.files[1].fallback != nil)
    #expect(result.files[2].fallback != nil)
    #expect(result.files[3].fallback != nil)
    #expect(result.classification == .containsFallback)
    #expect(truncated.files.isEmpty)
    #expect(truncated.classification == .truncated)
  }

  @Test
  func rejectsHunkWhoseBodyDoesNotMatchDeclaredRanges() throws {
    let patch = """
      diff --git a/file.txt b/file.txt
      --- a/file.txt
      +++ b/file.txt
      @@ -1,2 +1,2 @@
       only one line
      """

    let result = GitUnifiedPatchParser().parse(
      Data(patch.utf8), lane: .unstaged, generation: 1, renderPolicy: Self.policy)

    #expect(result.classification == .containsFallback)
    #expect(result.files.first?.hunks == nil)
    #expect(result.files.first?.fallback != nil)
  }

  @Test
  func decodesQuotedPathsAndParsesAddDeleteCopy() throws {
    let patch = """
      diff --git \"a/name\\040with\\040space.txt\" \"b/name\\040with\\040space.txt\"
      new file mode 100644
      --- /dev/null
      +++ \"b/name\\040with\\040space.txt\"
      @@ -0,0 +1 @@
      +new
      diff --git a/deleted.txt b/deleted.txt
      deleted file mode 100644
      --- a/deleted.txt
      +++ /dev/null
      @@ -1 +0,0 @@
      -gone
      diff --git a/source.txt b/copied.txt
      similarity index 100%
      copy from source.txt
      copy to copied.txt
      """

    let result = GitUnifiedPatchParser().parse(
      Data(patch.utf8), lane: .staged, generation: 3, renderPolicy: Self.policy)

    #expect(
      result.files.map(\.displayPath) == ["name with space.txt", "deleted.txt", "copied.txt"])
    #expect(result.files.map(\.status) == [.added, .deleted, .copied])
    #expect(result.files[2].oldDisplayPath == "source.txt")
  }

  @Test
  func decodesQuotedUtf8OctalPathAsOneUnicodeScalarSequence() throws {
    let patch = """
      diff --git \"a/\\303\\251.txt\" \"b/\\303\\251.txt\"
      --- \"a/\\303\\251.txt\"
      +++ \"b/\\303\\251.txt\"
      @@ -1 +1 @@
      -old
      +new
      """

    let result = GitUnifiedPatchParser().parse(
      Data(patch.utf8), lane: .unstaged, generation: 1, renderPolicy: Self.policy)

    #expect(result.files.first?.displayPath == "é.txt")
    #expect(result.files.first?.oldDisplayPath == nil)
    #expect(result.files.first?.fallback == nil)
  }

  @Test
  func modeChangeWithContentRetainsStructuredHunks() throws {
    let patch = """
      diff --git a/script.sh b/script.sh
      old mode 100644
      new mode 100755
      --- a/script.sh
      +++ b/script.sh
      @@ -1 +1 @@
      -echo old
      +echo new
      """

    let result = GitUnifiedPatchParser().parse(
      Data(patch.utf8), lane: .staged, generation: 1, renderPolicy: Self.policy)

    #expect(result.classification == .complete)
    #expect(result.files.first?.status == .typeChanged)
    #expect(result.files.first?.hunks?.count == 1)
    #expect(result.files.first?.fallback == nil)
  }

  @Test
  func parsesUnquotedBinaryPathContainingSpacesAsOneFile() throws {
    let patch = """
      diff --git a/a b.bin b/a b.bin
      index 1111111..2222222 100644
      Binary files a/a b.bin and b/a b.bin differ
      """

    let result = GitUnifiedPatchParser().parse(
      Data(patch.utf8), lane: .unstaged, generation: 1, renderPolicy: Self.policy)

    #expect(result.files.count == 1)
    #expect(result.files.first?.displayPath == "a b.bin")
    #expect(result.files.first?.oldDisplayPath == nil)
    #expect(result.files.first?.isBinary == true)
  }

  @Test
  func stripsGitMarkerTabSeparatorFromUnquotedSpacedPath() throws {
    let patch = """
      diff --git a/name with space.txt b/name with space.txt
      --- a/name with space.txt\t
      +++ b/name with space.txt\t
      @@ -1 +1 @@
      -old
      +new
      """

    let result = GitUnifiedPatchParser().parse(
      Data(patch.utf8), lane: .unstaged, generation: 1, renderPolicy: Self.policy)

    let file = try #require(result.files.first)
    #expect(file.displayPath == "name with space.txt")
    #expect(file.oldDisplayPath == nil)
    #expect(file.hunks?.first?.header == "@@ -1 +1 @@")
  }

  private static let policy = DiffRenderPolicy(
    budget: DiffRenderBudget(
      normalSourceBytes: 1_024,
      normalFileCount: 20,
      normalLineCount: 100,
      normalMaximumLineBytes: 256,
      highlightSourceBytes: 512,
      hardSourceBytes: 4_096,
      hardFileCount: 40,
      hardLineCount: 400,
      hardMaximumLineBytes: 1_024
    ),
    boundedFallbackBytes: 256
  )
}
