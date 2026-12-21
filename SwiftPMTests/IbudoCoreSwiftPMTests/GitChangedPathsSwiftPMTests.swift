import Foundation
import IbudoCore
import Testing

@Suite("GitChangedPathsSwiftPMTests")
struct GitChangedPathsSwiftPMTests {
  @Test
  func allAbsorbsAndPathsUnion() {
    #expect(GitChangedPaths.paths(["a"]).union(.paths(["b"])) == .paths(["a", "b"]))
    #expect(GitChangedPaths.paths(["a"]).union(.all) == .all)
    #expect(GitChangedPaths.all.union(.paths([])) == .all)
  }

  @Test
  func containsMatchesTheFileAndAnythingUnderAChangedDirectory() {
    let changed = GitChangedPaths.paths(["src/a.swift", "docs"])
    #expect(changed.contains("src/a.swift"))
    #expect(changed.contains("docs/guide/intro.md"))
    #expect(!changed.contains("src/b.swift"))
    #expect(!changed.contains("docs.md"))
    #expect(!changed.contains("sr"))
    #expect(GitChangedPaths.all.contains("anything"))
    #expect(!GitChangedPaths.paths([]).contains("anything"))
  }

  @Test
  func containsMatchesASubmoduleOrUntrackedDirectoryRowAboveAChangedFile() {
    let changed = GitChangedPaths.paths(["sub/x.swift", "new/file.txt"])
    #expect(changed.contains("sub"))
    #expect(changed.contains("new/"))
    #expect(!changed.contains("su"))
  }

  @Test
  func containsIgnoresUnicodeNormalisation() {
    let decomposed = "caf\u{65}\u{301}.txt"
    let precomposed = "caf\u{E9}.txt"
    #expect(GitChangedPaths.paths([decomposed]).contains(precomposed))
    #expect(GitChangedPaths.paths([precomposed]).contains(decomposed))
  }

  @Test
  func logReportsTheNewestChangeThatCanTouchAPath() {
    var log = GitContentChangeLog()
    #expect(log.lastChange(of: "src/a.swift") == 0)
    log.record(.paths(["src/a.swift"]))
    log.record(.paths(["src"]))
    log.record(.paths(["other.swift"]))
    #expect(log.version == 3)
    #expect(log.lastChange(of: "src/a.swift") == 2)
    #expect(log.lastChange(of: "src/deep/b.swift") == 2)
    #expect(log.lastChange(of: "other.swift") == 3)
    #expect(log.lastChange(of: "untouched.swift") == 0)
    #expect(log.lastChange(of: "src") == 2)
    log.record(.paths(["sub/x.swift"]))
    #expect(log.lastChange(of: "sub") == 4)
    #expect(log.lastChange(of: "new/") == 0)
  }

  @Test
  func logTreatsAllAsEveryPathAndForgetsEarlierNames() {
    var log = GitContentChangeLog()
    log.record(.paths(["a"]))
    log.record(.all)
    #expect(log.lastChange(of: "a") == 2)
    #expect(log.lastChange(of: "b") == 2)
    log.record(.paths(["a"]))
    #expect(log.lastChange(of: "a") == 3)
    #expect(log.lastChange(of: "b") == 2)
  }

  @Test
  func logCollapsesToAllPastItsCap() {
    var log = GitContentChangeLog()
    log.record(.paths(Set((0...512).map { "file\($0)" })))
    #expect(log.version == 1)
    #expect(log.lastChange(of: "never-named") == 1)
  }

  @Test
  func logMatchesNamesAcrossUnicodeNormalisation() {
    var log = GitContentChangeLog()
    log.record(.paths(["caf\u{65}\u{301}.txt"]))
    #expect(log.lastChange(of: "caf\u{E9}.txt") == 1)
  }
}
