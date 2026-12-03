import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

/// Runs the scanner against the cases in `testdata/gitignore/cases.json`, whose expected files
/// come from real git (see `generate.py`). The Go scanner runs the same file.
@Suite("GitIgnoreFixtureSwiftPMTests")
struct GitIgnoreFixtureSwiftPMTests {
  private struct Fixture: Decodable {
    var cases: [Case]
  }

  private struct Case: Decodable {
    var name: String
    var repos: [String]
    var root: String?
    var globalIgnore: String?
    var files: [String: String]
    var expected: [String]
  }

  private static func loadCases() throws -> [Case] {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let url = repositoryRoot.appendingPathComponent(
      "RemoteHelpers/ibudo-remote/internal/remotefs/testdata/gitignore/cases.json")
    return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url)).cases
  }

  @Test
  func scannerMatchesGit() async throws {
    for fixtureCase in try Self.loadCases() {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ibudo-gitignore-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      let work = directory.appendingPathComponent("work", isDirectory: true)

      for repository in fixtureCase.repos {
        try FileManager.default.createDirectory(
          at: work.appendingPathComponent(repository).appendingPathComponent(".git"),
          withIntermediateDirectories: true)
      }
      for (path, contents) in fixtureCase.files {
        let url = work.appendingPathComponent(path)
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
      }
      let globalFile = directory.appendingPathComponent("global-ignore").path
      if let globalIgnore = fixtureCase.globalIgnore {
        try Data(globalIgnore.utf8).write(to: URL(fileURLWithPath: globalFile))
      }

      let root = work.appendingPathComponent(fixtureCase.root ?? "").standardizedFileURL
      let result = await LocalFileSearchIndexService(globalIgnoreFile: globalFile).rebuild(
        LocalFileSearchIndexRequest(
          workspaceID: "workspace", workspaceTabID: "tab", rootPath: root.path,
          sourcePaneContentID: "pane"))

      let files = result.records.filter { $0.kind == .file }.map(\.relativePath).sorted()
      #expect(files == fixtureCase.expected, "\(fixtureCase.name)")
    }
  }

  @Test
  func ignoredDirectoryIsNotVisitedAndDoesNotUseTheRecordBudget() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-gitignore-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try Data("ignored/\n".utf8).write(to: directory.appendingPathComponent(".gitignore"))
    for name in 0..<20 {
      let url = directory.appendingPathComponent("ignored/file-\(name).txt")
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: url)
    }
    try Data().write(to: directory.appendingPathComponent("kept.txt"))

    let result = await LocalFileSearchIndexService(
      globalIgnoreFile: directory.appendingPathComponent("none").path
    ).rebuild(
      LocalFileSearchIndexRequest(
        workspaceID: "workspace", workspaceTabID: "tab", rootPath: directory.path,
        sourcePaneContentID: "pane", budget: FileSearchScannerBudget(maxRecordCount: 3)))

    #expect(result.records.map(\.relativePath) == ["kept.txt"])
    #expect(result.status == .ready(result.summary))
  }
}
