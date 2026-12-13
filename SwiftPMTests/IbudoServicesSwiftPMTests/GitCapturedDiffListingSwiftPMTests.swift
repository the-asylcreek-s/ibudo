import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitCapturedDiffListingSwiftPMTests", .serialized)
struct GitCapturedDiffListingSwiftPMTests {
  /// One `--raw --numstat -z` read pairs each file's status and paths with its counts.
  /// A copy of an unchanged source is not paired: `--find-copies-harder` is off, so it lists as added.
  @Test
  func listsRenamesBinariesTypechangesAndTabsFromOneRead() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tab\tname.txt", "a\nb\n")
    try repo.write("source.txt", (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n")
    try repo.write("keep.txt", "keep\n")
    try Data([0, 1]).write(to: repo.root.appendingPathComponent("blob.bin"))
    try FileManager.default.createSymbolicLink(
      atPath: repo.root.appendingPathComponent("link").path, withDestinationPath: "keep.txt")
    try repo.git(["add", "-A"])
    try repo.git(["commit", "-m", "base"])
    try repo.git(["mv", "tab\tname.txt", "moved\tname.txt"])
    try repo.write("copy.txt", (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n")
    try Data([0, 2, 3]).write(to: repo.root.appendingPathComponent("blob.bin"))
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("link"))
    try repo.write("link", "now a file\n")
    try repo.git(["add", "-A"])
    try repo.git(["commit", "-m", "change"])

    let runner = GitProcessCommandRunner()
    let result = await runner.run(GitCommandRequest(
      repoRoot: repo.canonicalRoot, repositoryID: GitRepositoryID(root: repo.canonicalRoot),
      arguments: GitCapturedDiffListing.arguments(base: "HEAD~1", target: "HEAD"), timeout: 10,
      requestID: GitRequestID("listing"), stdoutLimit: 1_048_576, stderrLimit: 4_096))
    #expect(result.succeeded)
    let files = Dictionary(uniqueKeysWithValues: try GitCapturedDiffListing.files(result.stdout, generation: 1)
      .map { ($0.displayPath, $0) })

    #expect(Set(files.keys) == ["moved\tname.txt", "copy.txt", "blob.bin", "link"])
    #expect(files["moved\tname.txt"]?.status == .renamed)
    #expect(files["moved\tname.txt"]?.oldDisplayPath == "tab\tname.txt")
    #expect(files["copy.txt"]?.status == .added)
    #expect(files["copy.txt"]?.oldDisplayPath == nil)
    #expect(files["blob.bin"]?.status == .modified)
    #expect(files["blob.bin"]?.stats == DiffStats(additions: 0, deletions: 0))
    #expect(files["link"]?.status == .typeChanged)
    #expect(files["link"]?.stats == DiffStats(additions: 1, deletions: 1))
    #expect(files.values.allSatisfy { $0.loadState == .unloaded && $0.hunks == nil })
  }

  @Test
  func truncatedOrMismatchedOutputIsAParseFailure() {
    let raw = ":100644 100644 aaaaaaa bbbbbbb R100\0old.txt\0new.txt\0"
    let outputs = [
      raw + "1\t1\t\0old.txt\0",  // rename counts cut before the new path
      raw + "1\t1\t\0",  // rename counts cut before both paths
      ":100644 100644 aaaaaaa bbbbbbb R100\0old.txt\0",  // raw rename cut before the new path
      ":100644 100644 aaaaaaa bbbbbbb M\0",  // raw record without its path
      raw + "1\t1\t\0old.txt\0other.txt\0",  // counts for a different path
      raw,  // no counts
      raw + "1\t1\t\0old.txt\0new.txt\0" + "2\t0\textra.txt\0",  // counts without a raw record
    ]
    for output in outputs {
      #expect(throws: GitCapturedDiffError.parseFailure, "\(output.debugDescription)") {
        try GitCapturedDiffListing.files(Data(output.utf8), generation: 1)
      }
    }
  }
}
