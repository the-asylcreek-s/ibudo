import Foundation
import Testing

@testable import IbudoCore

@Suite("SSHFileIndexContractsSwiftPMTests")
struct SSHFileIndexContractsSwiftPMTests {
  @Test
  func decodesTheHelpersOpenPageAndRefreshReplies() throws {
    let decoder = JSONDecoder()
    let opened = try decoder.decode(
      SSHFileIndexOpened.self,
      from: Data(
        #"{"generation":"g1","cursor":7,"token":"4","pages":2,"total":3000,"limited":["recordCount"],"skipped":5,"depth":3,"elapsed":120}"#
          .utf8))
    #expect(
      opened
        == SSHFileIndexOpened(
          generation: "g1", cursor: 7, token: "4", pages: 2, total: 3000,
          limited: [.recordCount], skipped: 5, depth: 3, elapsed: 120))

    // A helper that watches the folder says so; one that predates watching says nothing.
    let watched = try decoder.decode(
      SSHFileIndexOpened.self,
      from: Data(
        #"{"generation":"g1","cursor":7,"token":"","pages":0,"total":0,"limited":[],"skipped":0,"depth":0,"elapsed":1,"watching":true}"#
          .utf8))
    #expect(watched.watching && !opened.watching)

    let page = try decoder.decode(
      [SSHFileIndexRecord].self,
      from: Data(#"[{"p":"src/a.go","k":"file","s":12,"m":1.5},{"p":"src","k":"directory","s":0,"m":2}]"#.utf8))
    #expect(page == [.init(p: "src/a.go", k: "file", s: 12, m: 1.5), .init(p: "src", k: "directory", s: 0, m: 2)])

    let changes = try decoder.decode(
      SSHFileIndexChanges.self,
      from: Data(
        #"{"generation":"g1","cursor":9,"reset":false,"upserts":[{"p":"b.go","k":"file","s":1,"m":3}],"removes":["a.go"],"limited":[]}"#
          .utf8))
    #expect(
      changes
        == SSHFileIndexChanges(
          generation: "g1", cursor: 9, upserts: [.init(p: "b.go", k: "file", s: 1, m: 3)],
          removes: ["a.go"]))
  }

  @Test
  func everyRequestNamesItsRoot() {
    #expect(SSHFileIndexRequest.open(root: "/a", noise: []).root == "/a")
    #expect(SSHFileIndexRequest.page(root: "/b", token: "t", page: 0).root == "/b")
    #expect(SSHFileIndexRequest.refresh(root: "/c", indexGeneration: "g", cursor: 1).root == "/c")
    #expect(SSHFileIndexRequest.changes(root: "/d", indexGeneration: "g", cursor: 1).root == "/d")
    #expect(SSHFileIndexRequest.watch(root: "/e", after: 1, noise: []).root == "/e")
    #expect(SSHFileIndexRequest.watchPaths(root: "/f", after: 1, noise: []).root == "/f")
  }

  @Test
  func decodesTheHelpersWatchReplies() throws {
    let decoder = JSONDecoder()
    let changed = try decoder.decode(
      SSHFileWatchChanges.self,
      from: Data(
        #"{"after":1099511627778,"changed":true,"watching":true,"directories":[".","src"],"invalidatedDirectories":["src/new"]}"#
          .utf8))
    #expect(
      changed
        == SSHFileWatchChanges(
          after: 1_099_511_627_778, changed: true, directories: [".", "src"],
          invalidatedDirectories: ["src/new"]))

    // A lost position and a folder that cannot be watched leave the lists out.
    let rescan = try decoder.decode(
      SSHFileWatchChanges.self, from: Data(#"{"after":0,"changed":true,"watching":true,"rescan":true,"directories":null}"#.utf8))
    #expect(rescan.rescan && rescan.directories.isEmpty)
    let unwatched = try decoder.decode(
      SSHFileWatchChanges.self, from: Data(#"{"after":0,"changed":false,"watching":false}"#.utf8))
    #expect(!unwatched.watching && !unwatched.changed)

    let paths = try decoder.decode(
      SSHFileWatchChanges.self,
      from: Data(#"{"after":3,"changed":true,"watching":true,"paths":["main.go","main.go.swp"]}"#.utf8))
    #expect(paths.paths == ["main.go", "main.go.swp"] && paths.directories.isEmpty)
  }
}
